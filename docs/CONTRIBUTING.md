# Contributing

Rules for every change to this repository. Source: `docs/ULTRAPLAN.md` section 4 (worker protocol). If the two disagree, ULTRAPLAN wins; fix this file in the same PR.

## 4.1 Before starting
1. Read `AGENTS.md`, `docs/ULTRAPLAN.md` sections 0 and 1, your slice, and the skill(s) for the area.
2. Run `.agents/skills/writing-laravel-rust-apps/scripts/docs-path.sh` and read the guide for every framework API you will touch. Do not write a framework call from memory or from Laravel PHP.
3. Check the slices you depend on are merged to `main`.
4. Anything marked [A] in your slice: verify first. If it is false, stop and report; do not improvise an architecture change.

## 4.2 Branch and commits
- Branch `slice/Snn-short-name` from current `main`. **Never push to `main`**: a push to `main` deploys to production (ULTRAPLAN F12). Open a PR; merging is the release manager's step.
- One slice per PR. No drive-by refactors; note them in the PR instead.
- Commit subjects: `feat(accounts): ...`, `fix(...)`, `test(...)`, `docs(...)`, `chore(...)`, `ci(...)`, `db(...)` for migration-only commits. Imperative, under 72 characters. Body says why. Reference the slice id.
- Migrations in their own commit, before the code that needs them.
- No force-push after review has started; add commits.

## 4.3 Test before push
- Required before every push: `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test` (or `cargo test <filter>` during work, full run before the last push), `npm run types:check`, `npm run check`.
- Tests need a PostgreSQL the test user can create databases on [V]. If the worker's machine has none, say so in the PR and let PR CI be the gate; never claim "tests pass" without having seen them pass, locally or in CI, and link the run.
- Every slice ships tests in the same PR. No test, no review.
- Tests are HTTP feature tests with fakes (`queue::fake`, `mail::fake`, `storage::fake`, `event::fake`, HTTP fake), per AGENTS.md. Do not test the framework.

## 4.4 Migrations
- Additive only: new tables, new nullable or defaulted columns, new indexes. No drop, rename, type narrowing or `NOT NULL` without default on an existing table. The previous release must keep working against the new schema (ULTRAPLAN F12), and a rollback to it must too.
- Removing or renaming is expand-contract over at least two releases, and the contract step is its own slice with its own approval.
- Never edit a migration that has been merged. Add a new one.
- One table change per file (ULTRAPLAN F5). PostgreSQL only (no MySQL/MariaDB portability required). Use the schema builder; raw SQL only with a comment saying why. `jsonb`, partial indexes and GIN are allowed where a slice justifies them. No Postgres enum types (use text plus validation; enums are hard to change forward-only).
- Identifier names under 64 characters (composite FK and index names get long; pass `.name(..)`).
- Data backfills are idempotent and chunked, and run in a non-transactional migration only when they must [V option exists].
- Every new tenant-owned table: `tenant_id` not null + FK, `unique(tenant_id, id)` if anything will reference it, indexes leading with `tenant_id`, and its name added to `scripts/check-tenant-scope.sh` in the same commit.

## 4.5 Secrets and data
- Never commit `.env`, tokens, keys, passwords, `DATABASE_URL` values, production dumps, or customer data. `.env.example` holds names and harmless defaults only.
- Factories and fixtures use Faker data and `example.com` addresses. No real names, emails or phone numbers.
- Do not print secrets or database rows in PR text, logs or chat. Before pushing: `git diff --cached` read through, and `git status` shows no stray files.
- New environment variables are read through `src/config/` and documented by name in `docs/DEPLOY.md`.
- If a secret is found already in the checkout or history, stop and report; do not print it.

## 4.6 Clean up when finished
- Disk is tight (about 7 GB free). After the last push: `cargo clean` in the repo, then check the shared build dir is gone as well (`~/.cargo/build/laravel-rust`, ULTRAPLAN F14; [A] that `cargo clean` removes a custom `build-dir`: check with `du -sh` and remove that directory if it remains). Do not delete `~/.cargo/registry` (the framework docs live there).
- Remove `node_modules/.vite`, `public/build` and any scratch files. Leave the worktree on `main`, clean.
- Report: branch, PR link, head SHA, CI run link, migrations added, assumptions verified or broken, anything deferred.

## 4.7 Stop and ask
Stop and report rather than decide when: a slice needs a destructive migration; a framework API in this plan does not exist; a new dependency, third-party service or cost is needed; the slice cannot be finished in one session (propose a split); or you find a tenant-isolation hole in merged code (that is urgent).

