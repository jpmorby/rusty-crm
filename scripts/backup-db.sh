#!/usr/bin/env bash
# Nightly PostgreSQL backup (ULTRAPLAN O7). Run as the site user on the server.
# Reads the connection from ~/.env (DATABASE_URL); never prints the password.
# Encrypts with a symmetric gpg passphrase read from ~/.backup-passphrase (mode 600).
# Keeps the newest 7 dumps in ~/backups. Off-server copy is a separate sysadmin task.
set -euo pipefail
umask 077
cd "$HOME"
dir="$HOME/backups"; mkdir -p "$dir"
[ -r "$HOME/.backup-passphrase" ] || { echo "missing ~/.backup-passphrase" >&2; exit 1; }
url=$(sed -n 's/^DATABASE_URL=//p' .env | head -n1)
parsed=$(python3 - "$url" <<'PY'
import sys, urllib.parse as u
p = u.urlparse(sys.argv[1])
print(u.unquote(p.username or ''), u.unquote(p.password or ''), p.path.lstrip('/'))
PY
)
read -r user pass db <<<"$parsed"
sock=$(python3 -c 'import sys,urllib.parse as u;print(u.parse_qs(u.urlparse(sys.argv[1]).query).get("host",["/var/run/postgresql"])[0])' "$url")
out="$dir/$db-$(date -u +%Y%m%dT%H%M%SZ).dump.gpg"
PGPASSWORD="$pass" pg_dump -h "$sock" -U "$user" -Fc "$db" \
  | gpg --batch --yes --pinentry-mode loopback --symmetric --cipher-algo AES256 \
        --passphrase-file "$HOME/.backup-passphrase" -o "$out"
[ -s "$out" ] || { echo "empty backup" >&2; rm -f "$out"; exit 1; }
ls -1t "$dir"/*.dump.gpg | tail -n +8 | xargs -r rm -f
echo "backup ok: $(basename "$out") $(stat -c %s "$out") bytes"
