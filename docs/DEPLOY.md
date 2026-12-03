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
- `~/.env` needs: APP_KEY, APP_ENV=production, APP_DEBUG, APP_URL, DB_CONNECTION=postgres, DATABASE_URL. Never commit `~/.env`.

## Database (PostgreSQL)
Production is PostgreSQL. DB user `rusty_mo1_crm`. No password goes in this repo, an issue or chat.

Unix socket (preferred), socket directory `/var/run/postgresql`:

    DATABASE_URL=postgres://rusty_mo1_crm@%2Fvar%2Frun%2Fpostgresql/DBNAME

The host is the socket directory, percent-encoded (`/` = `%2F`). SQLx then connects to `/var/run/postgresql/.s.PGSQL.5432`. Equivalent form: `postgres:///DBNAME?host=/var/run/postgresql&user=rusty_mo1_crm`.

TCP fallback, if the socket is not reachable from the container:

    DATABASE_URL=postgres://rusty_mo1_crm@10.169.0.24:5432/DBNAME

Password, if the server asks for one: keep it out of `DATABASE_URL` and put it in `~/.pgpass` (mode 0600, line `*:5432:DBNAME:rusty_mo1_crm:<password>`) or `PGPASSWORD` in `~/.env`. SQLx reads both when the URL has no password. If it must go in the URL, percent-encode it.

`DBNAME` is a placeholder: use the database name Enhance shows for the site.

What is verified and what is not:
- [V] Framework: feature `database-postgres` (laravel-rust 0.1.4 `Cargo.toml`). A `DATABASE_URL` starting `postgres://` or `postgresql://` selects the Postgres driver and is parsed by SQLx's `PgConnectOptions` unchanged (laravel-rust-database 0.1.4 `db/backend.rs`).
- [V] SQLx 0.9.1 (`sqlx-postgres/src/options/parse.rs`): a host starting with `/` after percent-decoding is a socket directory; so is a `host=` query value starting with `/`; both have upstream unit tests. Without a URL password, SQLx uses `PGPASSWORD`, then `PGPASSFILE` / `~/.pgpass`. `Application::run` exports `.env` into the process environment before connecting (laravel-rust 0.1.4 `foundation/console.rs`), so `PGPASSWORD` in `~/.env` reaches SQLx.
- [A] Not tested against the server: that `/var/run/postgresql` exists inside the website container, the server's auth method for `rusty_mo1_crm` on the socket (peer auth would fail, as the OS user is `rusty_mo1`), the database name, the server version, and that `10.169.0.24:5432` is reachable from the container.
- [A] `.pgpass` host matching with a socket: SQLx matches on the host it was given, so use `*` in the host field.

## Backups
`pg_dump -Fc` of the database (owner to be named, ULTRAPLAN O7), plus `~/shared/storage`. Dumps never go into git or issues.

## Verify
`curl -s -o /dev/null -w '%{http_code}' https://rusty.morby.org/up` returns 200; `cat deploys/current/REVISION`; migration lines in the deploy log.

## Rollback
Panel deploy history: redeploy an earlier release still in `deploys/` (last 5 kept), or push a revert to `main` and let the pipeline rebuild. Migrations are forward-only, so keep them additive.

## Gotchas seen on first deploy
- `migrate --no-interaction` is answered "no" in production: use `--force`.
- (MariaDB era, superseded) nothing listened on TCP 3306 in the container; prefer the Postgres socket above.

## Database backups (O7)
- `scripts/backup-db.sh` runs `pg_dump -Fc`, encrypts with gpg (AES256, passphrase in `~/.backup-passphrase`, mode 600, never in git), writes to `~/backups`, keeps the newest 7.
- Tested 3 Dec 2026: dump decrypts and `pg_restore -l` lists 70 objects.
- Restore: `gpg --batch --pinentry-mode loopback --passphrase-file ~/.backup-passphrase -d FILE | pg_restore -h /var/run/postgresql -U rusty_mo1_crm -d DB --clean --if-exists`.
- Not yet done: a scheduler (the site container has no cron) and an off-server copy (needs a sysadmin item). Until the passphrase is escrowed off-server, losing the server loses the backups.
