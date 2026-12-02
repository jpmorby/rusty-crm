#!/usr/bin/env bash
# Tenant-scope lint (ULTRAPLAN 1.1 rule 8, CONTRIBUTING 4.4).
# Fails when code outside src/tenancy.rs and the model's own file queries a
# tenant-owned model or table directly instead of going through scoped().
#
# Usage: scripts/check-tenant-scope.sh [repo-root]
set -euo pipefail

# Tenant-owned tables, one "table:Model" entry each. Add the entry in the same
# commit as the migration that creates the table.
TENANT_TABLES=(
)

root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
src="$root/src"

if [[ ! -d "$src" ]]; then
    echo "check-tenant-scope: no src/ under $root" >&2
    exit 2
fi

snake() {
    sed -E 's/([a-z0-9])([A-Z])/\1_\2/g' <<<"$1" | tr '[:upper:]' '[:lower:]'
}

failed=0

for entry in "${TENANT_TABLES[@]}"; do
    table="${entry%%:*}"
    model="${entry#*:}"
    if [[ -z "$table" || -z "$model" || "$table" == "$entry" ]]; then
        echo "check-tenant-scope: bad entry '$entry' (want table:Model)" >&2
        exit 2
    fi
    model_file="src/models/$(snake "$model").rs"
    pattern="\\b${model}::(query\\(\\)|find\\(|find_or_fail\\(|all\\(|first_where\\()|db::table\\(\"${table}\"\\)"

    while IFS= read -r hit; do
        file="${hit%%:*}"
        rel="${file#"$root"/}"
        [[ "$rel" == "src/tenancy.rs" || "$rel" == "$model_file" ]] && continue
        echo "unscoped access to tenant table '$table': ${hit#"$root"/}"
        failed=1
    done < <(grep -rnE --include='*.rs' "$pattern" "$src" || true)
done

if [[ $failed -ne 0 ]]; then
    echo "check-tenant-scope: use scoped()/find_scoped instead (ULTRAPLAN 5.1)." >&2
    exit 1
fi

echo "check-tenant-scope: ok (${#TENANT_TABLES[@]} tenant tables)"
