#!/bin/bash
set -euo pipefail
exec > >(tee -a /var/log/user-data.log) 2>&1

echo "=== bootstrap ${environment} ==="

dnf update -y
dnf install -y docker jq
systemctl enable --now docker

# docker compose plugin
mkdir -p /usr/local/lib/docker/cli-plugins
curl -fsSL "https://github.com/docker/compose/releases/download/v2.29.7/docker-compose-linux-aarch64" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

install -d -m 0750 /opt/app

# --- deploy script (invoked by CI over SSM) ---
cat > /usr/local/bin/deploy-app.sh <<'DEPLOY'
#!/bin/bash
set -euo pipefail

TAG="${1:?usage: deploy-app.sh <tag>}"
REGION="${AWS_REGION:-${aws_region}}"
LOG_GROUP="${log_group}"
PORT="${app_port}"

# Authenticate to ECR without persisting credentials to disk.
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
REGISTRY="$${ACCOUNT_ID}.dkr.ecr.$${REGION}.amazonaws.com"
aws ecr get-login-password --region "$${REGION}" \
  | docker login --username AWS --password-stdin "$${REGISTRY}"

IMAGE="$${REGISTRY}/${project}/${environment}:$${TAG}"
echo "Pulling $${IMAGE}"
docker pull "$${IMAGE}"

# Blue-green-ish swap: start new container on a temp name, health check, swap.
docker rm -f app-new >/dev/null 2>&1 || true
docker run -d --name app-new \
  --restart unless-stopped \
  --log-driver=awslogs \
  --log-opt awslogs-region="$${REGION}" \
  --log-opt awslogs-group="$${LOG_GROUP}" \
  --log-opt awslogs-stream="$${TAG}" \
  -p "$${PORT}:8080" \
  -e PORT=8080 -e LOG_LEVEL=info -e ENVIRONMENT=${environment} -e APP_VERSION="$${TAG}" \
  --read-only --security-opt no-new-privileges:true \
  --memory 256m --cpus 0.5 \
  "$${IMAGE}"

for i in $(seq 1 30); do
  if docker exec app-new /app/server -healthcheck; then
    echo "new container healthy"
    docker rm -f app >/dev/null 2>&1 || true
    docker rename app-new app
    echo "deployed $${TAG}"
    exit 0
  fi
  sleep 2
done

echo "new container failed health check — discarding" >&2
docker logs --tail 50 app-new >&2 || true
docker rm -f app-new >&2 || true
exit 1
DEPLOY

chmod 0755 /usr/local/bin/deploy-app.sh

# --- initial deploy ---
export AWS_REGION="${aws_region}"
/usr/local/bin/deploy-app.sh "$(echo '${app_image}' | awk -F: '{print $NF}')" || true

echo "=== bootstrap complete ==="