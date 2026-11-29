# Minidata Deployment Operations

Operating/debugging the production Shelfd deployment on the homelab box `minidata`.
Public URL: `https://shelfd.thebenforce.com`. Local-dev workflow lives in `live-verification-workflow.md` — this file covers the deployed stack only.

## Topology (verified 2026-11)

- Host access: `ssh minidata` (from the dev Mac).
- Compose project: `/home/bforce/repos/pi-services/services/shelfd`.
- Container name: `shelfd`; image: `ghcr.io/thebenforce/shelfd:latest` (tracks this repo's release tags; compare with `git describe --tags`).
- Traefik publishes the public domain; inside the container the API listens on `8080`, so `docker exec shelfd curl -s http://127.0.0.1:8080/api/v1/...` works without routing through traefik.
- Database is the separate `postgres` container (image `pgvector/pgvector:pg17`, own compose project at `/home/bforce/repos/pi-services/resources/postgres`); there is no SQLite DB in the shelfd container. Jobs, books, plugin configs and uploads all live in Postgres. Query it directly: `ssh minidata "docker exec postgres psql '$DSN' -tAc '<sql>'"` where `DSN=$(ssh minidata 'docker exec shelfd printenv SHELFD_DATABASE_POSTGRES_DSN')` — the psql client ships in the pgvector image.
- Plugin files are bind-mounted: host `/opt/services/shelfd/plugins/<name>/` → container `/app/plugins/<name>/`.

## Auth for API calls

1. **Preferred**: the user API token from `~/.libby-downloader/config.yaml` (key `shelfd.token`, format `shelfd_<hex>` — file lives on the dev Mac). Works as `Authorization: Bearer <token>` against the public API; no password needed.
2. **Fallback** (mint a JWT locally): HS256-signed with the secret from `ssh minidata 'docker exec shelfd printenv SHELFD_JWT_SECRET'`, claims `{uid, sub, name, iss:"shelfd", iat, exp}` (unix seconds). The middleware validates signature + claims only — no `aud`/`scope` required. Fetch user ULIDs from Postgres:
   ```bash
   DSN=$(ssh minidata 'docker exec shelfd printenv SHELFD_DATABASE_POSTGRES_DSN')
   ssh minidata "docker exec postgres psql '$DSN' -tAc 'select id, username from users'"
   ```

## Recipes

- **Background-task ground truth**: `GET /api/v1/jobs` (Bearer) returns every job row regardless of UI state — use it first when the Background Tasks panel looks wrong.
- **Logs**: `ssh minidata 'docker logs shelfd --since 30m --tail 200'`. Plugin RPC errors appear alongside HTTP access lines.
- **Plugin user config**: `GET/PUT /api/v1/plugins/{name}/config`. Secrets come back as `__SHELFD_REDACTED__`; sending that sentinel back preserves the stored ciphertext (see `plugin-host-maintainer.md`, invariant 3).
- **Verify credentials without saving**: `POST /api/v1/plugins/{name}/auth/test` with body `{config: <draft form state>, index: N}` → `{ok, message}`. One real sign-in per call (can take minutes on slow library networks); `index` targets one library card, omitted = all sequentially.
- **Deploy new server code**: `cd /home/bforce/repos/pi-services/services/shelfd && docker compose pull shelfd && docker compose up -d shelfd` (tag comes from this repo's CI release).
- **Deploy plugin files**: scp rebuilt `dist/` + `plugin.json` into `/opt/services/shelfd/plugins/<name>/` on minidata, then `ssh minidata 'docker restart shelfd'`. Plugins marked `.shelfd-user-managed` are never overwritten by the container entrypoint, so file-level replacement survives future image deploys; alternatively re-upload the zip via the UI/API install flow.
