# syntax=docker/dockerfile:1.7

# Pinned to an explicit minor version. For full reproducibility also pin the
# digest: `docker buildx imagetools inspect gcr.io/distroless/static-debian12:nonroot`
ARG GO_VERSION=1.23.4
ARG DISTROLESS=gcr.io/distroless/static-debian12:nonroot

# ---------- build ----------
FROM golang:${GO_VERSION}-alpine3.20 AS builder
WORKDIR /src

ENV CGO_ENABLED=0 GOOS=linux

COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download

COPY . .
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    go build -trimpath -ldflags="-s -w" -o /out/server ./cmd/server

# ---------- runtime ----------
FROM ${DISTROLESS}

ARG APP_VERSION=0.0.0-dev
ARG VCS_REF=unknown
ARG BUILD_DATE=unknown

LABEL org.opencontainers.image.title="devops-task" \
      org.opencontainers.image.description="Hello-from-DevOps web service with Prometheus metrics" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.source="https://github.com/example/devops-task"

ENV PORT=8080 \
    LOG_LEVEL=info \
    ENVIRONMENT=production \
    APP_VERSION=${APP_VERSION}

WORKDIR /app
COPY --from=builder /out/server /app/server

# distroless "nonroot" is uid/gid 65532
USER nonroot:nonroot

EXPOSE 8080

# No shell in the image, so the binary probes itself.
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD ["/app/server", "-healthcheck"]

ENTRYPOINT ["/app/server"]