#!/bin/sh
# Enhance deploy script. The binary is prebuilt; this links shared state, migrates and prunes old releases.
set -e
chmod +x rusty-crm

# Shared state lives outside the release: ~/.env (not in git) and ~/shared/storage.
ln -sfn ../../.env .env
mkdir -p ../../shared/storage
[ -d storage ] && [ ! -L storage ] && cp -an storage/. ../../shared/storage/ 2>/dev/null || true
rm -rf storage
ln -sfn ../../shared/storage storage

./rusty-crm migrate --force

# Keep the newest 5 releases plus whatever "current" points at.
cd ..
keep=$(basename "$(readlink current 2>/dev/null)" 2>/dev/null || true)
ls -1t | grep -E '^[0-9a-f]{40}$' | tail -n +6 | while read -r old; do
    [ "$old" = "$keep" ] || rm -rf -- "$old"
done
