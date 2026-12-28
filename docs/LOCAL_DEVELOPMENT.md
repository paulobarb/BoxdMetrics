# Local development

How to run BoxdMetrics on your own machine, and the checks CI runs.

## Prerequisites

- Docker with Compose v2 (`docker compose`).
- Python 3.12 and Node.js 22, only if you want to run the tests and linters outside Docker.

## With Docker Compose

```bash
git clone https://github.com/paulobarb/BoxdMetrics.git
cd BoxdMetrics
docker compose up --build -d
```

Open http://localhost:5174 and upload `watched.csv`, `ratings.csv` and `diary.csv` from a Letterboxd export.

| Service | URL | Purpose |
|---------|-----|---------|
| Frontend | http://localhost:5174 | React app (Vite dev server) |
| API | http://localhost:8000 | FastAPI backend, reloads on code changes |
| API docs | http://localhost:8000/docs | OpenAPI/Swagger UI |
| Prometheus | http://localhost:9090 | Metrics scraping |
| Grafana | http://localhost:3000 | Dashboards |

Grafana runs with anonymous access and the Admin role, so keep this stack on your own machine.

To stop everything:

```bash
docker compose down
```

## Configuration

The stack needs no setup: `docker-compose.yaml` sets `API_SECRET_KEY` and `VITE_API_KEY` to the local placeholder `dev_secret_123`, and Redis for the rate limiter. The API has no default key: if you run the backend outside Docker, set `API_SECRET_KEY` yourself, or every upload returns 503, and set `REDIS_URL=memory://` unless Redis runs on `localhost:6379`. To run the frontend outside Docker, copy `src/frontend/.env.local.example` to `.env.local`. `VITE_API_KEY` ends up in the browser bundle, so it is never a secret (see [API key](SECURITY.md#api-key-not-a-secret)).

## Tests and checks

These are the commands CI runs. Run them from the repo root.

```bash
# Install the backend and dev dependencies (in a virtualenv), as CI does
pip install -r src/backend/requirements-lock.txt -r src/backend/requirements-dev.txt

# Backend tests (no Redis needed: conftest.py uses memory://)
PYTHONPATH=./src/backend python -m pytest ./src/backend/tests

# Lint and security checks. Use ruff 0.15.6: newer versions flag extra rules
ruff check src/backend
bandit -r src/backend -x src/backend/tests
pip-audit -r src/backend/requirements-lock.txt -r src/backend/requirements-dev.txt

# Frontend
cd src/frontend && npm ci && npm run lint && npm run build
```

## Project structure

```
BoxdMetrics/
├── src/
│   ├── backend/
│   │   ├── api/routes.py           # FastAPI endpoint (POST /api/upload)
│   │   ├── core/
│   │   │   ├── security.py         # API key check, rate limiter
│   │   │   └── config.py           # Environment config
│   │   ├── services/
│   │   │   └── etl_letterboxd.py   # CSV processing (pandas)
│   │   ├── main.py                 # FastAPI app and Lambda handler (Mangum)
│   │   ├── Dockerfile              # Local development
│   │   ├── Dockerfile.aws          # Production Lambda image
│   │   └── tests/
│   │       ├── test_routes.py      # API tests: auth, rate limit, upload validation
│   │       └── test_etl.py         # ETL unit tests
│   └── frontend/
│       ├── src/App.jsx             # React app
│       └── Dockerfile
├── infra/
│   ├── terraform/                  # Current Lambda infrastructure
│   ├── terraform-legacy/           # Old ECS Fargate version (reference only)
│   └── monitoring/                 # Prometheus config and Grafana dashboards
├── docs/
│   ├── ARCHITECTURE.md
│   ├── SECURITY.md
│   ├── LOCAL_DEVELOPMENT.md
│   └── architecture.svg / .png     # Diagram
├── .github/workflows/
│   ├── backend.yml                 # Checks, tests, image scan, deploy
│   ├── terraform.yml               # Terraform checks, plan comment on PRs
│   └── frontend.yml                # Frontend lint and build
└── docker-compose.yaml             # Local stack
```

## Local monitoring

Prometheus scrapes the API's `/metrics` endpoint, and Grafana loads two dashboards: request rate, latency and errors, plus container CPU and memory. The panels are described in [infra/monitoring/README.md](../infra/monitoring/README.md).
