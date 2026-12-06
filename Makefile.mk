.PHONY: test lint build up down monitoring health

test:
	go test -race -coverprofile=coverage.out -covermode=atomic ./...
	go tool cover -func=coverage.out | tail -1

lint:
	gofmt -l . | tee /dev/stderr | (! read)
	go vet ./...

build:
	docker build --build-arg APP_VERSION=0.0.0-local -t devops-task:local .

up:
	docker compose up -d --build

down:
	docker compose down

monitoring:
	docker compose -f docker-compose.monitoring.yml up -d

health:
	./scripts/system_health.sh