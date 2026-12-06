# demo-app

The platform's example tenant workload: a small notes API on Postgres. It is
here to show what a team gets from the platform, end to end:

- **A signed image.** `.github/workflows/demo-app.yaml` builds it, pushes it to
  `ghcr.io/charlmex/demo-app` and signs it with cosign (keyless) when a
  `demo-app-v*` tag is pushed. Kyverno's `verify-image-signatures` policy only
  admits it because of that signature.
- **A database with backups.** A CloudNativePG cluster, backed up to SeaweedFS
  through the Barman Cloud plugin, with point-in-time recovery.
- **Metrics, a canary and an SLO.** `http_requests_total` and
  `http_request_duration_seconds` feed an Argo Rollouts canary analysis and an
  availability SLO alert.

| Endpoint | |
|---|---|
| `GET /` | app name, version and the pod that answered |
| `GET /api/notes` | the latest 50 notes |
| `POST /api/notes` | `{"text": "..."}` adds one |
| `GET /healthz` | liveness |
| `GET /readyz` | readiness: the database answers |
| `GET /metrics` | Prometheus metrics |

`ERROR_RATE=0.5` makes half the requests to `/` fail, to watch a bad canary
get rolled back.

## Run it locally

```bash
docker run -d --name pg -e POSTGRES_PASSWORD=pg -p 5432:5432 postgres:18
DATABASE_URL=postgres://postgres:pg@localhost:5432/postgres go run .
curl -s localhost:8080/api/notes -d '{"text":"hello"}'
curl -s localhost:8080/api/notes
```

## Release

```bash
git tag demo-app-v0.1.0 && git push origin demo-app-v0.1.0
```

The workflow publishes and signs `ghcr.io/charlmex/demo-app:0.1.0`.
