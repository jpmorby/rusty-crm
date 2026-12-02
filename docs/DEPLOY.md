# Deploying rusty-crm (rusty.morby.org)

Host: Enhance website container, user `rusty_mo1` (website user only, never root).

## Flow
1. Push to `main` (GitHub jpmorby/rusty-crm). CI runs tests and lint.
2. Workflow `.github/workflows/release.yml` ("Build release branch") compiles the binary and frontend, assembles a release tree and force-publishes it to the `release` branch (one commit, "Release <main SHA>").
3. Enhance auto-deploys on every push to `release` (or "Deploy now" in the panel). It checks out into `deploys/<release SHA>/`, runs `deploy.sh`, and only on success points `deploys/current` at it and restarts the persistent app.
4. A failed `deploy.sh` leaves the previous release live.

## deploy.sh (source: `.github/release/deploy.sh`, copied into the release)
- `set -e`; `chmod +x rusty-crm`.
- Links `.env` to `~/.env` (kept on the server, outside git).
- Links `storage` to `~/shared/storage` (uploads, avatars and attachments persist across releases; any files in the release's own storage are copied in first).
- `./rusty-crm migrate --force` (once per deploy, not per restart).
- Keeps the newest 5 release directories (never `current`).

## Panel settings
- Startup: `./rusty-crm serve --host 0.0.0.0 --port 8000`, working dir `deploys/current`.
- `~/.env` needs: APP_KEY, APP_ENV=production, APP_DEBUG, APP_URL, DB_CONNECTION=mysql, DATABASE_URL. MariaDB is socket-only: `mysql://USER:PASS@localhost/DB?socket=/run/mysqld/mysqld.sock` (percent-encode the password). Never commit it.

## Verify
`curl -s -o /dev/null -w '%{http_code}' https://rusty.morby.org/up` returns 200; `cat deploys/current/REVISION`; migration lines in the deploy log.

## Rollback
Panel deploy history: redeploy an earlier release still in `deploys/` (last 5 kept), or push a revert to `main` and let the pipeline rebuild. Migrations are forward-only, so keep them additive.

## Gotchas seen on first deploy
- `migrate --no-interaction` is answered "no" in production: use `--force`.
- Nothing listens on TCP 3306 in the container: use the socket.
