# rusty-crm ULTRAPLAN

Advisor plan, 2 Dec 2026. Planning only: nothing here is built yet.
Framework: `laravel-rust` 0.1.4 (docs read from `~/.cargo/registry/src/*/laravel-rust-0.1.4/docs`).
Read with `AGENTS.md`, `docs/ROADMAP.md`, `docs/DEPLOY.md`, `docs/BUILD-ENV.md`.

Legend: **[V]** verified in the installed 0.1.4 docs. **[A]** assumption not verified; the worker for that slice must check the docs or prove it with a test before relying on it.

---

## 0. Facts that shape everything

| # | Fact | Source | Consequence |
|---|---|---|---|
| F1 | No global query scopes and no soft-delete model support are documented. Scopes are opt-in: `fn x() -> db::Condition` passed to `.filter(..)`, or `.scope(fn)`. | [V] models.md "Scopes" | Tenant scoping cannot be automatic. It is a convention plus a lint plus tests (section 1.1). |
| F2 | Route model binding by primary key binds independently of any parent, with no extra filter. | [V] models.md "Route model binding", "Nested models" | `pub async fn show(account: Account)` on `/accounts/{account}` would leak across tenants. Banned for tenant-owned models. |
| F3 | Model hooks (`creating`, `updating`, `deleting`) and events (`Created/Updated/Deleted<M>`) run only for single-model writes. `insert`, `upsert`, `update_values`, and query-level `update`/`delete` skip both. | [V] models.md "Which writes run hooks and events" | Bulk writes need an explicit tenant filter and explicit audit. Reviewed by hand. |
| F4 | Context is task-local. `context::add_hidden/get_hidden` keep values out of logs. Context values propagate into queued jobs and workflows. `tokio::spawn` loses context; `laravel::task::spawn` keeps it. | [V] context.md, queues.md | The active tenant lives in context. Never `tokio::spawn`. |
| F5 | Migrations are forward-only (no `down`). On PostgreSQL a migration taking `&mut AnyTransaction` runs in one transaction, DDL included, so a failure rolls back cleanly. | [V] migrations.md | One table change per migration file still (small, reviewable). Additive only. |
| F6 | Packages integrate through `ServiceProvider` (`config`, `register`, `boot`) registered with `with_providers`; `Registrar` exposes `routing()`, `middleware()`, `events()`, `commands()`, `schedule()`, `migrations()`. Packages cannot register auth guards. | [V] packages.md | Plugins are compile-time. The framework already provides the wiring half. |
| F7 | Stateless auth is a `RequestGuard` service plus `Authenticate::via::<G>()`. | [V] authentication.md | API tokens need no extra framework. |
| F8 | `#[policy]` methods may be `async` and return `laravel::Result<Access>`; `before(user, ability)` exists. | [V] authorization.md | RBAC plugs into policies. |
| F9 | Default disk `local` = `storage/app/private`; `public` = `storage/app/public` served at `/storage`. `UploadedFile::store(dir).disk(..)`. `storage::fake`. | [V] filesystem.md | Private disk sits inside the `storage` symlink to `~/shared/storage`. |
| F10 | JSON: `col("data->key")`, `json_contains`, `json_has_key`, `json_length`; documented for PostgreSQL, MySQL and MariaDB. | [V] queries.md | Custom field values can live in a JSON column. |
| F11 | Worker: `queue:work --stop-when-empty --max-time=N`. Scheduler: cron running `schedule:run` each minute. | [V] queues.md, scheduling.md | Needs cron or a second process on Enhance (open item O2). |
| F12 | **Every push to `main` builds and force-publishes `release`, and Enhance auto-deploys it, running `migrate --force` before the switch.** | docs/DEPLOY.md, release.yml | No direct pushes to `main`. Old binary briefly runs against the new schema. |
| F13 | Production is PostgreSQL (decision 2 Dec 2026, replaces MariaDB). CI runs `postgres:16`. | ci.yml, DEPLOY.md | S01 pinned MariaDB; S01b switches CI, `.env.example` and the Cargo feature back to Postgres. Pin the CI major version to production's once known. |
| F14 | Cargo `build-dir` is `{cargo-cache-home}/build/laravel-rust`, not `./target`. `~/.cargo` is already 2.2 GB; 7 GB free. | .cargo/config.toml | "Clean target/" must also clear that build dir (section 4.6). |
| F15 | Tests get an isolated numbered DB copy per test and roll back; the DB user must be able to create databases. Test requests go to the `APP_URL` host. | [V] testing.md | Subdomain tenancy is awkward to test; session tenancy is not. |

## Open items for the parent / CTO (not decided here)

- **O1 Tenant resolution.** ROADMAP says subdomain or custom domain. That needs wildcard DNS and TLS for `*.rusty.morby.org` on Enhance, plus trusted hosts. Recommendation: MVP resolves the tenant from the signed-in user's membership (session), and subdomains are added later as an additive `tenant_domains` table and `route.domain("{account}...")` [V]. This is a change to ROADMAP wording; needs a yes.
- **O2 Queue and scheduler on Enhance.** Only `serve` is configured. Need either website-user cron (`schedule:run` each minute and `queue:work --stop-when-empty --max-time=50`) or a second persistent process. Whether the Enhance container allows either is unverified. Blocks S26 and everything after it that queues.
- **O3 Mail.** `.env.example` points at Resend. A Resend account is a third-party commitment. Until decided, `MAIL_MAILER=log`; invites show a copyable link.
- **O4 New crates.** `sha2`, `hex` (API tokens, webhook HMAC), `csv` (import/export). Each is named in its slice; confirm they are acceptable.
- **O5 Repo home.** Remote is GitHub `jpmorby/rusty-crm`; the estate rule is scm.morby.org. Not addressed here.
- **O6** Closed: production database is PostgreSQL (see Decisions). Production server major version still to confirm for the CI pin.
- **O7 Backups** of the database (`pg_dump -Fc`) and `~/shared/storage` are outside this repo. Someone must own them before real customer data arrives.
- **O8 Redis** is compiled in (`redis` feature) but assumed absent on Enhance. Plan uses database queue, cache and sessions.

---

## 1. Architecture decisions

### 1.1 Tenancy: shared database, `tenant_id` everywhere, one kernel module

**Decision.** One database, one schema. Every tenant-owned table has `tenant_id BIGINT NOT NULL`, a foreign key to `tenants`, and every index and unique key starts with `tenant_id`.

**Why.** One PostgreSQL database per site; schema-per-tenant would multiply migrations and breaks the "migrate once per deploy" route. Shared schema is how Salesforce does it.

**Identity.** `users` stays global (one login). `memberships (tenant_id, user_id, role_id, status)` joins users to tenants. A user may belong to several tenants and has one active tenant per session.

**Single enforcement point: `src/tenancy.rs`.** Nothing else reads or writes the tenant context.

1. `ResolveTenant` middleware (`#[middleware]` [V]) on every authenticated web route: reads the active tenant id from the session [A: session read/write API, see session.md], checks an active membership exists, then `context::add_hidden("tenant_id", id)` and `context::add("tenant", slug)` for logs [V]. No membership: redirect to tenant picker. Runs after `Authenticate`.
2. `tenancy::current() -> laravel::Result<TenantId>` fails closed: no tenant in context is an error, never "all tenants".
3. `tenancy::run_as(tenant_id, future)` for commands, scheduled work and tests. It sets and restores the context value.
4. Every tenant-owned model has, in its own file:
   - `pub fn in_tenant() -> db::Condition` (scope) and `pub fn scoped() -> Builder<Self>` = `Self::query().filter(Self::in_tenant())`.
   - `pub async fn find_scoped(id) -> laravel::Result<Self>` returning 404 on miss (404, not 403, per the skill's guidance).
   - `#[model(hooks)]`: `creating` sets `tenant_id` from context and aborts on mismatch; `updating` aborts if `tenant_id` changed [V: Draft get/set, Changes::has].
   - A shared trait `TenantOwned` is preferred if typed column constants can be used generically [A]. If not, a small `macro_rules!` in `tenancy.rs` generates the three functions. Do not hand-copy them.
5. Handlers for tenant-owned models take `Params<i64>` and call `find_scoped`. Implicit binding (`account: Account`) is banned (F2).
6. Child-to-parent references between tenant-owned tables use composite foreign keys `(tenant_id, parent_id) -> parent (tenant_id, id)` [V: `table.foreign([..]).references(table, [..])`], with `unique([tenant_id, id])` on the parent. The database then refuses a cross-tenant link even if the application is wrong.
7. Jobs carry `tenant_id` as a field as well as inheriting context, and start with `tenancy::run_as`. Belt and braces: context propagation is documented [V] but a job retried after a deploy must not depend on it.
8. Lint: `scripts/check-tenant-scope.sh` (CI step) fails when a file outside `src/tenancy.rs` and the model's own file calls `::query()`, `::find(`, `::find_or_fail(`, `::all(`, `first_where(` on a tenant-owned model, or uses `db::table("<tenant table>")`. The list of tenant-owned tables is one array in that script, extended in the same commit as the migration.
9. Tests: every tenant-owned resource has the isolation suite in section 5.1.

**Platform (non-tenant) tables:** `tenants`, `users`, `sessions`, `cache`, `jobs`, `migrations`, plugin registry. Everything else is tenant-owned.

**Deletes.** `deleted_at` via `table.soft_deletes()` [V column helper only]. `in_tenant()` does not hide deleted rows; `scoped()` does; `scoped_with_deleted()` exists for the recycle bin. Hard delete only by a retention job.

### 1.2 Metadata-driven objects and fields

**Decision: hybrid storage.**
- Standard objects (Account, Contact, Lead, Opportunity, ...) have real tables with typed columns, plus one `custom_fields JSON NOT NULL DEFAULT '{}'` column.
- Custom objects use one generic table `records (tenant_id, object_id, name, owner_id, data JSON, timestamps, deleted_at)`.
- `object_definitions (tenant_id NULL for standard, key, label, plural_label, is_custom, plugin_key NULL)` and `field_definitions (tenant_id, object_key, api_name, label, field_type, required, unique_within_tenant, options JSON, position, deactivated_at)`.
- Standard objects and their built-in fields are declared in code (`src/metadata/standard.rs`), not rows, so a deploy cannot drift from the binary. Tenant rows only add to them.

**Why.** Typed columns keep core reporting, indexes and foreign keys honest; JSON gives tenants fields with no DDL at runtime (runtime DDL on a shared database is the thing to avoid). Use `jsonb` columns (`table.jsonb(..)` [V schema builder]); GIN or expression indexes on hot custom-field paths are an option later.

**Rules.**
- Field types (MVP): text, long_text, number, decimal, boolean, date, datetime, picklist, multi_picklist, email, phone, url, lookup. Formula, roll-up and auto-number are later.
- `api_name` is immutable, lowercase snake, custom ones end `__c`. Renaming changes the label only.
- Removing a field sets `deactivated_at`; data stays.
- Dynamic input cannot use a static `Valid<T>` struct. Handlers accept the typed part via `Valid<T>` and the custom part as a `serde_json::Map`, validated by `metadata::validate(object, map)` which returns framework-style field errors [A: how to return custom validation errors in the same shape; see validation.md / errors.md].
- Filter and sort on custom fields go through `metadata::query` which builds `col("custom_fields->api_name")` from a definition, never from raw user input (allow-list).
- Later, when a tenant needs fast filters: additive `record_field_index (tenant_id, object_key, record_id, field_id, value_string, value_number, value_date)` maintained on write. Not MVP.
- [A] JSON path queries through the builder behave on `jsonb` as documented for PostgreSQL. S14 must include a test that runs on the Postgres CI image.

### 1.3 Plugins

**Decision: compile-time plugins only.** A plugin is Rust code built into the binary. Per-tenant enablement is data.

**Why.** Production has no toolchain and runs one prebuilt binary; dynamic libraries have no stable Rust ABI; running third-party code in-process breaks tenant isolation. Third parties integrate through the REST API and webhooks. A WASM sandbox is a P5+ question.

**Shape.** Each plugin provides two things:
1. A framework `ServiceProvider` [V] for routes, migrations, listeners, commands, schedule.
2. An implementation of our trait in `src/plugins/mod.rs`:

```rust
pub trait Plugin: Send + Sync + 'static {
    fn manifest(&self) -> Manifest;            // key, name, version, requires: &[&str]
    fn objects(&self) -> Vec<ObjectSpec>;      // standard objects it adds
    fn fields(&self) -> Vec<FieldSpec>;        // fields it adds to existing objects
    fn permissions(&self) -> Vec<PermissionSpec>;
    fn nav(&self) -> Vec<NavItem>;
    fn settings(&self) -> Vec<SettingSpec>;
    // async lifecycle hooks, run inside tenancy::run_as(tenant):
    // on_enable, on_disable, on_upgrade(from_version)
}
```

(Sketch only. Async-in-trait style and object safety are for S29 to settle.)

**Lifecycle.** registered (compiled in, listed in `src/plugins/registry.rs`) -> installed (its migrations ran at deploy; tables exist for all tenants, each with `tenant_id`) -> enabled for a tenant (`tenant_plugins` row, `on_enable` runs) -> disabled (row marked, data kept, routes 404, nav hidden, listeners no-op) -> purged (explicit, later).

**Rules.**
- Plugin routes are compiled in for everyone, so every plugin route group has `EnsurePluginEnabled::<P>` middleware which 404s when the tenant has not enabled it. Listeners and jobs check the same.
- Plugin tables are named `plg_<key>_<table>` and follow section 1.1 in full.
- A plugin may only touch core through public functions in `src/tenancy.rs`, `src/access/`, `src/metadata/`, `src/audit.rs`, `src/events/`. No reaching into other plugins' tables.
- Plugins start as modules under `src/plugins/<key>/`. Moving them to workspace crates is a later refactor. [A] that an in-crate `ServiceProvider` registered with `with_providers` works the same as one from a crate; if not, register plugin routes/migrations directly from `src/app.rs` and keep only our trait.
- Plugin migrations sit in `database/migrations/` with the plugin key in the filename until plugins become crates (the `migrations!` macro scans one directory at compile time [V]).

### 1.4 RBAC, record sharing, field-level security

**One module: `src/access/`.** Policies call it; nothing else decides access.

**Layer 1, object permissions.** Permission keys are strings: `<object>.read|create|update|delete|view_all|modify_all` and system keys (`users.manage`, `roles.manage`, `settings.manage`, `audit.view`, `api.use`, `data.export`, `data.import`, `plugins.manage`). Tables: `roles (tenant_id, name, is_system)`, `role_permissions (tenant_id, role_id, permission)`. MVP: one role per membership. Permission sets (additive grants on top of the role) are a later additive table. Default roles seeded per tenant: Administrator, Standard User, Read Only. The permission set for the request is loaded once with `#[laravel::once]` [V].

**Layer 2, record access.** Every record has `owner_id`. `object_sharing (tenant_id, object_key, default_access private|read|read_write)`. `record_shares (tenant_id, object_key, record_id, grantee_type user|role, grantee_id, access read|edit, reason manual|rule)`. One function builds the visibility condition for list queries: `view_all` OR default is public OR `owner_id = me` OR a share row exists (subquery, [V] "Subqueries and exists"). The same rules as a per-record check for show/update/delete. Role hierarchy, groups, teams, territories and sharing rules come later and only add reasons and grantee types.

**Layer 3, field-level security.** `field_permissions (tenant_id, role_id, object_key, field_api_name, readable, editable)`, default allow. Enforced in exactly two places: `access::present(record)` strips unreadable fields before anything is sent to Inertia or the API, and `access::writable(input)` drops or rejects uneditable fields before save. Rule from S23 on: object data is never passed to `props!` or `Json` except through `present`.

**Policies.** One `#[policy]` struct per object in the model file (AGENTS.md convention), delegating to `access::`. Handlers call `authorize` explicitly; every `#[laravel::input]` declares its `#[validate(...)]` authorisation.

### 1.5 Audit log

- `audit_logs (id, tenant_id, actor_type user|api_token|system|plugin, actor_id NULL, action, object_key, record_id NULL, changes JSON, ip, user_agent, request_id, created_at)`. Index `(tenant_id, object_key, record_id, created_at)` and `(tenant_id, created_at)`.
- Append-only: no update or delete code path, no route. Pruning is a later retention job.
- Written by `audit::record(..)` called from action functions inside the same `db::transaction` as the change, so there is no change without its audit row. Not from queued listeners: queued `Updated` events carry changed column names without values [V].
- `changes` is `{field: [old, new]}` built from `Changes` [V] or by hand for bulk writes (F3).
- Redaction list in one place: passwords, token hashes, webhook secrets, encrypted columns. Values for those are recorded as `"[redacted]"`.
- Also audited: logins and failures, role and permission changes, metadata changes, plugin enable/disable, exports, token creation and revocation.

### 1.6 API and webhooks

**API.**
- `/api/v1/...` in `src/routes/api.rs`. Bearer tokens through a `RequestGuard` [V].
- `api_tokens (tenant_id, user_id, name, token_prefix, token_hash, abilities JSON, last_used_at, expires_at, revoked_at)`. Token = `rcrm_` + random; stored as SHA-256 hex; shown once. A token belongs to one tenant and one user; the guard sets the tenant context itself (same `tenancy` function as the middleware).
- A token never has more access than its user; `abilities` only narrows.
- Same action functions, policies and `access::present` as the web UI. No second code path.
- Rate limit per token and per IP (rate-limiting.md; exact API for the worker to read). Deterministic ordering with `id` tie-breaker; cursor pagination [V exists].
- Errors as JSON with stable codes. Cross-tenant ids return 404.
- GraphQL, bulk API, OAuth apps: later.

**Webhooks (outbound).**
- `webhook_endpoints (tenant_id, url, secret (encrypted column [V encryption.md]), events JSON, active, failure_count, disabled_at)` and `webhook_deliveries (tenant_id, endpoint_id, event, payload JSON, status, attempts, response_status, next_attempt_at, delivered_at)`.
- Domain events (`record.created|updated|deleted`, `lead.converted`, ...) are dispatched from action functions after commit; a listener creates delivery rows; a queued job sends them.
- Each delivery: HMAC-SHA256 signature header over timestamp + body, unique delivery id, 10 s timeout, retries with backoff, endpoint auto-disabled after repeated failure.
- SSRF: https only; resolve the host and refuse loopback, private, link-local and the estate's own ranges; no redirects followed. Tested with the HTTP client fake [V http-client.md has fakes].
- Payloads go through `access::present` as the endpoint's creating user.

### 1.7 Background jobs

- `QUEUE_CONNECTION=database` (jobs table migration already exists). `sync` in tests (already set in `src/testing.rs`).
- Jobs in `src/jobs/`, discovered automatically [V]. Each carries `tenant_id` and ids, not models with stale data; idempotent; safe to retry.
- Scheduled work is thin: the schedule calls a job or function that loops tenants with `tenancy::run_as`.
- Dispatch inside `db::transaction` waits for commit [V].
- Durable multi-step flows (lead conversion with side effects, imports) may use framework workflows later; not in MVP.
- Runtime on Enhance is O2.

### 1.8 File storage

- Disk: `local` (private) only. Nothing customer-owned on the `public` disk.
- Path: `tenants/{tenant_id}/{yyyy}/{mm}/{generated name}`. The original filename is stored in the database, never used on disk.
- `files (tenant_id, disk, path, original_name, mime, size_bytes, sha256, uploaded_by, deleted_at)` and `attachments (tenant_id, file_id, object_key, record_id)`.
- Download only through a handler that loads the file with `find_scoped`, checks access to the parent record, and streams it with `Content-Disposition: attachment` and `X-Content-Type-Options: nosniff`.
- Upload validation: size cap, extension and sniffed-type allow-list, no SVG/HTML served inline. Per-tenant quota column on `tenants`.
- All access through `laravel::storage` so a later move to S3 (`s3` feature) is configuration.
- Releases never ship files in `storage/`; `deploy.sh` already links `~/shared/storage`.

### 1.9 Smaller decisions

- Keys: `BIGINT` auto-increment ids. Ids are safe to expose because every lookup is tenant-scoped.
- Money: `decimal(18,2)` plus a 3-letter currency code; one currency per tenant in MVP.
- Time: UTC in the database, `laravel::now()` only; tenant and user time zone are display concerns.
- Frontend: one metadata-driven `RecordList`, `RecordForm`, `RecordDetail` set in `resources/js/components/records/`. Shared Inertia props: user, tenant, permissions, nav. A hidden button is not a control; the handler authorises.
- Search MVP: SQL `LIKE` / full-text on name fields per object. The framework search engine (`database` driver) is a later slice.
- Session, cache, queue: database drivers (O8).

---

## 2. Salesforce capability map

| Area | Salesforce capability | MVP (slices) | Later |
|---|---|---|---|
| Platform | Org / multi-tenancy | S02-S04 | Custom domains, sandboxes, tenant cloning |
| Platform | Users, profiles, permission sets | S03, S06, S07 | Permission sets, SSO/SAML, MFA, login IP ranges |
| Platform | Role hierarchy, OWD, sharing | S11, S12 | Hierarchy roll-up, groups, teams, sharing rules, territories |
| Platform | Field-level security | S23 | Page layouts per profile, record types |
| Platform | Setup audit trail, field history | S08 | Retention policies, event monitoring |
| Platform | Custom fields | S13, S14 | Formula, roll-up, validation rules, dependent picklists |
| Platform | Custom objects | S31 | Relationships between custom objects, page layout editor |
| Platform | AppExchange / packages | S29, S30 | Plugin crates, marketplace, external apps (OAuth) |
| Platform | REST API | S24, S25 | Bulk API, GraphQL, SDK, composite requests |
| Platform | Outbound messages / platform events | S27, S28 | Inbound webhooks, event replay, streaming |
| Platform | Files | S22 | Versions, previews, virus scan, S3 |
| Sales | Accounts, Contacts | S09, S10 | Account hierarchy, contact roles, person accounts |
| Sales | Leads, conversion | S16, S17 | Assignment rules, web-to-lead, scoring |
| Sales | Opportunities, stages, pipeline | S18, S19 | Forecasting, splits, sales paths |
| Sales | Products, price books | S35 | Quotes, quote PDFs, orders, contracts |
| Sales | Activities (tasks, events, calls), notes | S20, S21 | Calendar sync, email logging, reminders |
| Sales | Campaigns | S30 (as first plugin) | Campaign influence, members import |
| Productivity | List views | S15 | Inline edit, mass actions, kanban for any object |
| Productivity | Global search | S34 | Framework search engine, relevance, recent items |
| Productivity | Import / export | S32, S33 | Dedup on import, scheduled export |
| Productivity | Reports, dashboards | none | Report builder, charts, scheduled reports |
| Productivity | Email templates, integration | none | Depends on O3 |
| Productivity | Duplicate rules | none | Matching rules, merge |
| Automation | Workflow / Flow, approvals, escalation | none | P3 in ROADMAP; framework workflows |
| Service | Cases, queues, SLAs, knowledge, portal | none | P4; Cases as second plugin |
| Intelligence | Forecasting, scoring, assistants | none | P6 |
| Commercial | Billing, plans, limits | Tenant quota column only | Plans, metering |

MVP exit: a tenant can sign up, invite users with roles, manage accounts, contacts, leads, opportunities, activities, notes and files, add custom fields and one custom object, restrict records and fields, see an audit trail, use a token API and receive webhooks, and enable one plugin; with isolation tests on every object.

---

## 3. Backlog

Each slice is one worker session, one branch, one PR. Migration names are suggestions; generate with `laravel make:migration <name>` [V] so timestamps are real. "Std tests" means the isolation suite of section 5.1 plus happy-path CRUD.

### Phase 0: foundation

**S01 CI parity and guard rails**
- Goal: CI tests on the production database engine (now PostgreSQL, see S01b); PRs run CI; `scripts/check-tenant-scope.sh` exists (empty table list) and runs in CI; `docs/CONTRIBUTING.md` holds section 4.
- Files: `.github/workflows/ci.yml`, `scripts/check-tenant-scope.sh`, `docs/CONTRIBUTING.md`. Migrations: none.
- Tests: existing two tests pass on the CI database.
- Accept: green CI on a PR; the script fails on a deliberately bad sample (fixture in the PR description, not committed).
- Risks: the database service image health check and the framework's test-database creation rights [V requirement]; duplicated `--health-retries` line in ci.yml should be cleaned. Depends: O6.

**S02 Tenants and memberships (data only)**
- Goal: `Tenant` and `Membership` models with factories.
- Files: `src/models/tenant.rs`, `membership.rs`, `mod.rs`. Migrations: `create_tenants_table` (name, slug unique, status, storage_quota_bytes, timestamps), `create_memberships_table` (tenant_id, user_id, role_id nullable for now, status, unique(tenant_id,user_id)).
- Tests: factory creates; unique slug; unique membership.
- Accept: `migrate` clean on empty and on the current production schema. Risks: none notable. Depends: S01.

**S03 Authentication pages**
- Goal: register (creates user + tenant + owner membership in one transaction), login with throttling, logout. Load the `auth-and-authorization` skill first.
- Files: `src/http/handlers/auth/*`, `src/routes/web.rs`, `resources/js/pages/auth/*`. Migrations: none.
- Tests: register, login, bad password, throttle, logout, guest redirect.
- Accept: no user enumeration in error messages; passwords never serialised. Risks: scaffold auth API details (read authentication.md). Depends: S02.

**S04 Tenancy kernel**
- Goal: section 1.1 items 1-5 and 8: `src/tenancy.rs`, `ResolveTenant`, tenant picker/switch handler, the `TenantOwned` trait or macro, test helper to act as a user in a tenant, tenant in shared Inertia props and log context.
- Files: `src/tenancy.rs`, `src/http/middleware/resolve_tenant.rs`, `src/app.rs`, `src/http/handlers/tenants/switch.rs`, `handle_inertia_requests.rs`, `tests/tenancy.rs`. Migrations: none.
- Tests: no tenant in context = error; switching to a tenant without membership is refused; suspended membership refused; context value present in a dispatched job (`queue` sync).
- Accept: the remaining `example_middleware` is removed or justified; kernel has no `unwrap`. Risks: session API [A]; generic trait over column constants [A]. Depends: S03.

**S05 App shell**
- Goal: authenticated layout, nav from a server-provided list, tenant switcher, empty dashboard, 403/404 pages.
- Files: `resources/js/layouts/*`, `components/*`, `pages/Dashboard.tsx`, a dashboard handler. Migrations: none.
- Tests: dashboard needs login and a tenant; nav prop present.
- Accept: `npm run types:check` and `npm run check` clean. Risks: scope creep into styling. Depends: S04.

**S06 Roles and permissions**
- Goal: section 1.4 layer 1. Default roles seeded when a tenant is created (and backfilled for existing tenants by an idempotent data migration).
- Files: `src/access/mod.rs`, `src/models/role.rs`, registration action, role admin handlers and pages. Migrations: `create_roles_table`, `create_role_permissions_table`, `add_role_foreign_key_to_memberships` (column already exists from S02).
- Tests: std tests on roles; permission denied = 403 for same-tenant, 404 cross-tenant; system roles cannot be deleted; last Administrator cannot be demoted.
- Accept: permissions loaded once per request (query count asserted, see 5.2). Risks: privilege escalation by editing own role. Depends: S04.

**S07 Member administration**
- Goal: list members, invite by email (signed, expiring link; mail via `mail::fake` in tests, O3), change role, deactivate.
- Files: `src/http/handlers/members/*`, `src/models/invitation.rs`, pages. Migrations: `create_invitations_table` (tenant_id, email, role_id, token_hash, expires_at, accepted_at).
- Tests: std tests; expired and reused tokens refused; invite cannot grant a role the inviter could not assign; deactivated member loses access at next request.
- Accept: invitation tokens stored hashed. Risks: token leakage in logs. Depends: S06.

**S08 Audit log kernel**
- Goal: section 1.5: table, `audit::record`, redaction list, admin viewer with filters; wire into S03 (logins), S06, S07.
- Files: `src/audit.rs`, `src/models/audit_log.rs`, `src/http/handlers/audit_logs.rs`, page. Migrations: `create_audit_logs_table`.
- Tests: std tests (read side); a role change writes one row with old and new; redacted fields; a rolled-back transaction leaves no audit row; no update/delete route exists.
- Accept: viewer paginated with deterministic order. Risks: table growth (indexes as specified). Depends: S06.

### Phase 1: first objects and the record pattern

**S09 Accounts (the reference object)**
- Goal: full CRUD for accounts following every rule in section 1. This slice is the template every later object copies, so it gets the strictest review.
- Files: `src/models/account.rs` (model, factory, policy, scope, hooks), `src/http/handlers/accounts.rs`, `src/routes/web.rs`, `resources/js/pages/accounts/*`, `tests/accounts.rs`, tenant-table list in the lint script. Migrations: `create_accounts_table` (tenant_id, owner_id, name, website, phone, industry, billing address columns, `custom_fields` JSON, timestamps, soft deletes; `unique(tenant_id,id)`; index `(tenant_id, name)`).
- Tests: std tests; audit rows on create/update/delete; soft delete hides from lists.
- Accept: no implicit model binding; list paginated; sort allow-listed. Risks: becoming the template for mistakes. Depends: S06, S08.

**S10 Contacts**
- Goal: contacts belonging to an account (optional), composite FK.
- Files: `src/models/contact.rs`, handlers, pages, tests. Migrations: `create_contacts_table`.
- Tests: std tests; cannot attach a contact to another tenant's account (422/404 and the FK refuses it at DB level); account page lists contacts without N+1.
- Accept: eager loading or `with_count` on lists. Risks: composite FK naming (63-byte identifier limit on PostgreSQL). Depends: S09.

**S11 Ownership and org-wide defaults**
- Goal: section 1.4 layer 2 without manual shares: `owner_id` semantics, `object_sharing` table and settings page, the visibility condition applied to accounts and contacts lists and per-record checks, `view_all`/`modify_all`.
- Files: `src/access/records.rs`, account and contact models/handlers, settings handler and page. Migrations: `create_object_sharing_table`.
- Tests: private default: user B cannot see or open user A's record (404) in the same tenant; `view_all` can; read default allows view not edit; owner change audited.
- Accept: one function builds the condition; list is one query plus count. Risks: forgetting the per-record check on update/delete. Depends: S10.

**S12 Manual record shares**
- Goal: share a record with a user or role (read/edit), revoke.
- Files: `src/models/record_share.rs`, `src/http/handlers/records/shares.rs`, share dialog component. Migrations: `create_record_shares_table`.
- Tests: std tests; share grants exactly the stated level; only owner or `modify_all` can share; grantee must be in the same tenant.
- Accept: index `(tenant_id, object_key, record_id)` and `(tenant_id, grantee_type, grantee_id)`. Risks: subquery cost on large lists. Depends: S11.

**S13 Metadata registry**
- Goal: `src/metadata/` with the code-declared standard objects and fields, `object_definitions`/`field_definitions` tables, and a describe function feeding the frontend.
- Files: `src/metadata/{mod,standard,describe}.rs`, models, `resources/js/types/metadata.ts`. Migrations: `create_object_definitions_table`, `create_field_definitions_table`.
- Tests: describe returns standard fields for accounts/contacts; tenant A's custom definitions absent for tenant B.
- Accept: describe result memoised per request. Risks: over-design; keep to what S14/S15 need. Depends: S10.

**S14 Custom fields on standard objects**
- Goal: admin UI to add/deactivate custom fields (MVP types) on accounts and contacts; values validated by `metadata::validate`; rendered by the generic form/detail components.
- Files: `src/metadata/{validate,fields}.rs`, `src/http/handlers/settings/fields.rs`, record components, account/contact handlers. Migrations: none (columns exist).
- Tests: each field type accepts good and rejects bad input; required enforced; unknown keys rejected; deactivated field hidden but data kept; JSON filter query works on the Postgres CI image.
- Accept: `api_name` immutable; limit of custom fields per object. Risks: validation error shape [A]; `jsonb` path behaviour [A]. Depends: S13.

**S15 List views**
- Goal: metadata-driven columns, filters (allow-listed operators per type), sort, pagination; saved per-user and shared `list_views`.
- Files: `src/metadata/query.rs`, `src/models/list_view.rs`, `src/http/handlers/list_views.rs`, `RecordList` component. Migrations: `create_list_views_table`.
- Tests: std tests; filter on standard and custom field; unknown field or operator rejected; injection attempt in sort/filter key rejected; filters never widen record visibility.
- Accept: no raw SQL built from input. Risks: this is the classic injection point. Depends: S14, S11.

**S16 Leads**
- Goal: lead CRUD with status picklist, using the pattern and generic components.
- Files: `src/models/lead.rs`, handlers, pages, tests, metadata standard entry. Migrations: `create_leads_table`.
- Tests: std tests + sharing tests. Accept: as S09. Risks: low. Depends: S15.

**S17 Lead conversion**
- Goal: convert a lead into account + contact (+ optional opportunity once S18 exists) in one transaction; sub-resource handler `leads/conversion` (AGENTS.md: no custom verbs).
- Files: `src/actions/convert_lead.rs`, `src/http/handlers/leads/conversion.rs`, page. Migrations: `add_conversion_columns_to_leads` (converted_at, converted_account_id, converted_contact_id; nullable).
- Tests: converts once only; failure rolls everything back; needs create permission on targets; audit rows for all three; custom fields with the same api_name copied.
- Accept: idempotent under double submit. Risks: partial conversion. Depends: S16.

**S18 Opportunities and stages**
- Goal: opportunities (account, amount, currency, close date, stage) and tenant-configurable `pipeline_stages` (name, position, probability, is_won, is_closed), defaults seeded per tenant.
- Files: models, handlers, pages, settings page for stages. Migrations: `create_pipeline_stages_table`, `create_opportunities_table`.
- Tests: std tests on both; stage change audited; amount is decimal, not float; cannot delete a stage in use.
- Accept: money rule 1.9. Risks: backfill of default stages for existing tenants must be idempotent. Depends: S15.

**S19 Pipeline kanban**
- Goal: board grouped by stage with drag to change stage and totals per column.
- Files: `src/http/handlers/opportunities/board.rs`, `opportunities/stage.rs` (sub-resource update), `pages/opportunities/Board.tsx`.
- Migrations: none. Tests: board respects record visibility; stage update authorised; totals correct; query count fixed regardless of card count.
- Accept: no N+1; capped cards per column with "more". Risks: frontend size. Depends: S18.

**S20 Activities**
- Goal: tasks, events and logged calls as one `activities` table linked polymorphically (`object_key`, `record_id`) to any record, with due date, status, assignee; timeline on record pages; "my tasks" list.
- Files: `src/models/activity.rs`, handlers, timeline component. Migrations: `create_activities_table`.
- Tests: std tests; cannot link to a record the user cannot see; parent in another tenant refused; timeline has no N+1.
- Accept: polymorphic parent resolved through one `metadata` lookup, not a match per caller. Risks: polymorphic links have no DB foreign key, so the application check is the only guard: test it. Depends: S11, S16.

**S21 Notes**
- Goal: rich-text-free notes on any record (plain text or sanitised markdown), same linking as S20.
- Files: `src/models/note.rs`, handlers, component. Migrations: `create_notes_table`.
- Tests: std tests; output escaped (XSS test with a script payload). Accept: no raw HTML rendering. Risks: XSS. Depends: S20.

**S22 Files and attachments**
- Goal: section 1.8.
- Files: `src/models/{file,attachment}.rs`, `src/http/handlers/files.rs`, `records/attachments.rs`, upload component, `src/config/filesystems.rs` only if needed. Migrations: `create_files_table`, `create_attachments_table`.
- Tests (with `storage::fake`): std tests; download of another tenant's file id = 404; path contains the tenant id; oversize and disallowed type refused; quota enforced; filename with `../` harmless; download headers set.
- Accept: nothing written outside the private disk. Risks: path traversal, stored XSS via inline rendering. Depends: S20.

**S23 Field-level security**
- Goal: section 1.4 layer 3; settings page per role; retrofit `access::present` / `access::writable` into every existing object handler.
- Files: `src/access/fields.rs`, `src/models/field_permission.rs`, settings handler/page, all object handlers. Migrations: `create_field_permissions_table`.
- Tests: unreadable field absent from page props, list view columns, filters and sort (cannot filter on a field you cannot read); uneditable field ignored or rejected on write; default allow.
- Accept: lint or test proves no handler serialises an object model directly. Risks: touching many files; do accounts first, then the rest mechanically. Depends: S15, S22.

### Phase 2: API, jobs, webhooks

**S24 API tokens**
- Goal: section 1.6 tokens: create/list/revoke UI, `RequestGuard`, `/api/v1/me`.
- Files: `src/auth/api_tokens.rs`, `src/models/api_token.rs`, handlers, `src/routes/api.rs`, `src/app.rs` if guard registration is needed [A], `Cargo.toml` (`sha2`, `hex`; O4). Migrations: `create_api_tokens_table`.
- Tests: std tests; valid token = 200 with tenant context; revoked/expired/garbage = 401; plaintext never stored or logged; needs `api.use`; deactivated member's token dies.
- Accept: constant-format token, shown once. Risks: token in logs or audit. Depends: S08.

**S25 REST API for records**
- Goal: `/api/v1/{object}` list/show/create/update/delete for accounts and contacts through one generic resource handler reusing actions, policies, `present`, list-view query; rate limiting; `docs/API.md`.
- Files: `src/http/handlers/api/records.rs`, `src/routes/api.rs`, docs. Migrations: none.
- Tests: std tests over the API; token abilities narrow access; FLS and sharing honoured; rate limit returns 429; pagination stable.
- Accept: no logic duplicated from web handlers. Risks: divergence between web and API paths. Depends: S24, S23.

**S26 Queue and scheduler runtime**
- Goal: database queue live in production with a documented runner (O2), `schedule:run`, a heartbeat job proving it, update `docs/DEPLOY.md`.
- Files: `docs/DEPLOY.md`, `.env.example`, `src/jobs/heartbeat.rs`, `src/app.rs` schedule. Migrations: none (jobs table exists; add failed-jobs/batches tables only if the queue guide requires them [A]).
- Tests: job handled directly; schedule lists the task.
- Accept: evidence from production that a queued job ran after a deploy; worker restarts on deploy so it never runs an old binary [V concern in queues.md]. Risks: Enhance limits; a stale worker binary. Depends: O2.

**S27 Domain events and webhook endpoints**
- Goal: `src/events/records.rs` events dispatched from action functions; endpoint CRUD UI with secret shown once.
- Files: events, `src/models/webhook_endpoint.rs`, handlers, page. Migrations: `create_webhook_endpoints_table`.
- Tests: std tests; events fire after commit only (`event::fake`); URL validation refuses http, IPs in private ranges and localhost; secret encrypted at rest and redacted in audit.
- Accept: events carry ids and tenant id, not whole models. Risks: SSRF via DNS; validate again at send time (S28). Depends: S25.

**S28 Webhook delivery**
- Goal: delivery rows, queued send job with HMAC signature, retries/backoff, auto-disable, delivery log page with redelivery.
- Files: `src/jobs/deliver_webhook.rs`, `src/listeners/queue_webhooks.rs`, `src/models/webhook_delivery.rs`, page. Migrations: `create_webhook_deliveries_table`.
- Tests (HTTP fake, `queue::fake`): signature verifies; retry on 500; stops after N; disabled endpoint not called; resolved private address refused at send; payload respects FLS; tenant A's event never reaches tenant B's endpoint.
- Accept: timeout set; no redirects. Risks: retry storms; SSRF. Depends: S26, S27.

### Phase 3: plugins and platform

**S29 Plugin kernel**
- Goal: section 1.3: trait, registry, `tenant_plugins`, `EnsurePluginEnabled`, settings page to enable/disable, nav and permissions merged from enabled plugins, metadata merged from plugins. Ships with a trivial in-tree test plugin compiled only under `cfg(test)`.
- Files: `src/plugins/{mod,registry}.rs`, middleware, `src/models/tenant_plugin.rs`, handlers, page, `src/app.rs`, `docs/PLUGINS.md`. Migrations: `create_tenant_plugins_table`.
- Tests: disabled = routes 404 and nav absent; enabling in tenant A does not enable in B; `on_enable` runs once and in the right tenant; missing dependency refused; enable/disable audited.
- Accept: `docs/PLUGINS.md` is enough for a worker to write a plugin. Risks: [A] in-crate `ServiceProvider`; async trait objects. Depends: S23.

**S30 Campaigns plugin (first real plugin)**
- Goal: campaigns and campaign members (leads/contacts) built only against the public plugin surface.
- Files: `src/plugins/campaigns/*`, pages under `resources/js/pages/plugins/campaigns/`. Migrations: `create_plg_campaigns_campaigns_table`, `create_plg_campaigns_members_table`.
- Tests: std tests; all routes 404 when disabled; data survives disable then enable.
- Accept: no edits to core files except the registry line (if more are needed, the kernel is missing something: report it rather than patching around). Risks: reveals kernel gaps. Depends: S29.

**S31 Custom objects**
- Goal: tenant-defined objects stored in `records`, with fields, list views, CRUD, sharing, FLS, activities, notes, files and API all working through the generic paths.
- Files: `src/models/record.rs`, `src/http/handlers/records.rs`, `settings/objects.rs`, generic pages. Migrations: `create_records_table` (index `(tenant_id, object_id, id)` and `(tenant_id, object_id, name)`).
- Tests: std tests; object key collision with standard objects refused; object from tenant A unusable in B; limit on objects per tenant.
- Accept: no new per-object code needed to add an object. Risks: the generic path may have hidden per-object assumptions from earlier slices. Depends: S25, S29.

**S32 CSV import**
- Goal: upload CSV, map columns to fields, queued import in chunks with per-row errors and a result file.
- Files: `src/jobs/import_records.rs`, `src/models/import.rs`, handlers, pages, `Cargo.toml` (`csv`; O4). Migrations: `create_imports_table`.
- Tests: std tests; rows validated by the same rules as the form; job runs in the right tenant; needs `data.import`; bad rows reported not fatal; row cap; no fixture with real personal data.
- Accept: uses create paths that run hooks and audit (F3), or audits explicitly. Risks: bulk insert bypassing hooks; memory on large files. Depends: S26, S22, S31.

**S33 CSV export**
- Goal: export a list view to CSV by queued job, download via the files handler, expiring.
- Files: `src/jobs/export_records.rs`, handlers. Migrations: `create_exports_table`.
- Tests: std tests; respects sharing and FLS; needs `data.export`; export audited; formula-injection cells (`=`, `+`, `-`, `@`) neutralised.
- Accept: streamed/chunked, not loaded whole. Risks: data exfiltration: audit plus permission. Depends: S32.

**S34 Global search**
- Goal: one search box across accounts, contacts, leads, opportunities and custom records by name fields.
- Files: `src/search.rs`, handler, component. Migrations: additive indexes only if measured need.
- Tests: results limited to tenant and to visible records; unreadable fields not matched; fixed query count.
- Accept: input bound, never interpolated. Risks: leak via search is the usual isolation hole. Depends: S31.

**S35 Products and price books**
- Goal: products, price books, price book entries, opportunity line items; opportunity amount from lines.
- Files: models, handlers, pages. Migrations: `create_products_table`, `create_price_books_table`, `create_price_book_entries_table`, `create_opportunity_line_items_table`.
- Tests: std tests on each; totals in decimal; cross-tenant product on a line refused by FK.
- Accept: four migrations, one table each (F5). Risks: slice is large; split products/price books from line items if the session runs long. Depends: S18.

**S36 Recycle bin and retention**
- Goal: list and restore soft-deleted records; scheduled purge after N days per tenant; audit-log retention job.
- Files: `src/http/handlers/recycle_bin.rs`, `src/jobs/purge_deleted.rs`, schedule. Migrations: none.
- Tests: std tests; restore needs delete permission; purge runs per tenant and removes attachments' files; purge audited.
- Accept: purge is chunked. Risks: irreversible deletes: dry-run flag on the command. Depends: S26, S31.

Suggested order: S01-S08, S09-S15, S16-S23, S24-S28, S29-S36. S26 can move earlier as soon as O2 is answered. S18/S19 and S20-S22 can run in parallel with each other once S15 is merged, but two workers must not both edit `src/routes/web.rs` or the lint table list without rebasing.

---

## 4. Worker protocol

### 4.1 Before starting
1. Read `AGENTS.md`, this file's sections 0 and 1, your slice, and the skill(s) for the area.
2. Run `.agents/skills/writing-laravel-rust-apps/scripts/docs-path.sh` and read the guide for every framework API you will touch. Do not write a framework call from memory or from Laravel PHP.
3. Check the slices you depend on are merged to `main`.
4. Anything marked [A] in your slice: verify first. If it is false, stop and report; do not improvise an architecture change.

### 4.2 Branch and commits
- Branch `slice/Snn-short-name` from current `main`. **Never push to `main`**: a push to `main` deploys to production (F12). Open a PR; merging is the release manager's step.
- One slice per PR. No drive-by refactors; note them in the PR instead.
- Commit subjects: `feat(accounts): ...`, `fix(...)`, `test(...)`, `docs(...)`, `chore(...)`, `ci(...)`, `db(...)` for migration-only commits. Imperative, under 72 characters. Body says why. Reference the slice id.
- Migrations in their own commit, before the code that needs them.
- No force-push after review has started; add commits.

### 4.3 Test before push
- Required before every push: `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test` (or `cargo test <filter>` during work, full run before the last push), `npm run types:check`, `npm run check`.
- Tests need a PostgreSQL the test user can create databases on [V]. If the worker's machine has none, say so in the PR and let PR CI be the gate; never claim "tests pass" without having seen them pass, locally or in CI, and link the run.
- Every slice ships tests in the same PR. No test, no review.
- Tests are HTTP feature tests with fakes (`queue::fake`, `mail::fake`, `storage::fake`, `event::fake`, HTTP fake), per AGENTS.md. Do not test the framework.

### 4.4 Migrations
- Additive only: new tables, new nullable or defaulted columns, new indexes. No drop, rename, type narrowing or `NOT NULL` without default on an existing table. The previous release must keep working against the new schema (F12), and a rollback to it must too.
- Removing or renaming is expand-contract over at least two releases, and the contract step is its own slice with its own approval.
- Never edit a migration that has been merged. Add a new one.
- One table change per file (F5). PostgreSQL only (no MySQL/MariaDB portability required). Use the schema builder; raw SQL only with a comment saying why. `jsonb`, partial indexes and GIN are allowed where a slice justifies them. No Postgres enum types (use text plus validation; enums are hard to change forward-only).
- Identifier names under 64 characters (composite FK and index names get long; pass `.name(..)`).
- Data backfills are idempotent and chunked, and run in a non-transactional migration only when they must [V option exists].
- Every new tenant-owned table: `tenant_id` not null + FK, `unique(tenant_id, id)` if anything will reference it, indexes leading with `tenant_id`, and its name added to `scripts/check-tenant-scope.sh` in the same commit.

### 4.5 Secrets and data
- Never commit `.env`, tokens, keys, passwords, `DATABASE_URL` values, production dumps, or customer data. `.env.example` holds names and harmless defaults only.
- Factories and fixtures use Faker data and `example.com` addresses. No real names, emails or phone numbers.
- Do not print secrets or database rows in PR text, logs or chat. Before pushing: `git diff --cached` read through, and `git status` shows no stray files.
- New environment variables are read through `src/config/` and documented by name in `docs/DEPLOY.md`.
- If a secret is found already in the checkout or history, stop and report; do not print it.

### 4.6 Clean up when finished
- Disk is tight (about 7 GB free). After the last push: `cargo clean` in the repo, then check the shared build dir is gone as well (`~/.cargo/build/laravel-rust`, F14; [A] that `cargo clean` removes a custom `build-dir`: check with `du -sh` and remove that directory if it remains). Do not delete `~/.cargo/registry` (the framework docs live there).
- Remove `node_modules/.vite`, `public/build` and any scratch files. Leave the worktree on `main`, clean.
- Report: branch, PR link, head SHA, CI run link, migrations added, assumptions verified or broken, anything deferred.

### 4.7 Stop and ask
Stop and report rather than decide when: a slice needs a destructive migration; a framework API in this plan does not exist; a new dependency, third-party service or cost is needed; the slice cannot be finished in one session (propose a split); or you find a tenant-isolation hole in merged code (that is urgent).

---

## 5. Advisor review checklist (applied to every slice)

### 5.1 Tenant isolation (blocking)
For every tenant-owned resource touched, tests exist where tenants A and B each have data and a user of A:
- [ ] index/list returns none of B's rows (also via filters, sort, search, counts, totals, dashboards).
- [ ] show, edit, update, delete, and every sub-resource of a B id return 404 and change nothing (`assert_database_has` for B's row afterwards).
- [ ] create/update with a foreign id pointing at a B row (account_id, owner_id, role_id, file_id, record_id, stage_id, ...) is refused.
- [ ] `tenant_id` in the request body is ignored or rejected.
- [ ] the same through the API with a token, where the object has API routes.
- [ ] jobs, listeners, scheduled work and webhooks act only in the originating tenant.
- [ ] No implicit route model binding of a tenant-owned model. No query on a tenant-owned table outside `scoped()`/`find_scoped`. Lint script updated and green.
- [ ] Bulk writes (`insert`, `upsert`, query `update`/`delete`) carry an explicit tenant condition and explicit audit.
- [ ] New table follows 4.4's last bullet; composite FK used for tenant-owned parents.
- [ ] No `tokio::spawn`; no cache key, file path, rate-limit key or broadcast channel without the tenant id in it.

### 5.2 Queries and N+1
- [ ] Lists eager load or use `with_count`; at least one test creates 1 and then N rows and shows the query count does not grow ([A] a query listener usable in tests; see database.md "Listening for queries").
- [ ] Pagination everywhere, with `ORDER BY` ending in `id`. No unbounded `all`.
- [ ] Indexes match the filters and sorts added, leading with `tenant_id`.
- [ ] Large work is chunked or streamed; no whole-table loads in jobs.
- [ ] Per-request lookups (permissions, metadata, tenant) memoised, not repeated per row.

### 5.3 Security
- [ ] Every handler authorises explicitly (policy via `access::`); every `#[laravel::input]` has a `#[validate(...)]` authorisation attribute. UI hiding is not counted.
- [ ] Record-level check on show/update/delete as well as list; FLS through `present`/`writable` (from S23).
- [ ] Input validated; mass assignment impossible (explicit fields); sort/filter keys allow-listed; no string-built SQL.
- [ ] Output: no raw HTML rendering of user content; CSV cells neutralised; download headers set.
- [ ] Secrets hashed or encrypted at rest; nothing sensitive in logs, audit `changes`, Inertia props or error messages. `#[serde(skip)]` on secret fields.
- [ ] Outbound HTTP: https, SSRF guard, timeout, no redirects.
- [ ] Uploads: size, type, quota, private disk, generated names.
- [ ] Rate limits on auth, invitations, tokens and API.
- [ ] CSRF untouched on web routes; state changes are never GET.
- [ ] Audit row written in the same transaction for every state change.
- [ ] No new dependency without it being named in the slice; no secrets, real personal data or `.env` in the diff.

### 5.4 Upgrade and rollback paths
- [ ] Migrations additive, one table per file, PostgreSQL-valid, never editing merged ones; names 63 bytes or fewer.
- [ ] Previous release runs against the new schema (new columns nullable or defaulted; no code assumes backfill finished).
- [ ] Backfills idempotent; safe to re-run after a half-applied migration.
- [ ] Clean `migrate` from empty and from the current production schema (CI proves the first; the PR states how the second was reasoned).
- [ ] Framework APIs used match the 0.1.4 docs (reviewer spot-checks each new one); no pattern that fights the framework and would break on a `laravel-rust` bump.
- [ ] Queued job payloads stay backward compatible (a job queued by the old binary may run on the new one): add fields as optional.
- [ ] Rollback route stated in the PR: redeploy previous release from Enhance history, with a note if the schema change makes that unsafe.

### 5.5 Design and maintainability
- [ ] Follows AGENTS.md: resource verbs only, sub-resource handlers for other operations, factory and policy in the model file, no speculative layers, no `utils`.
- [ ] Copies the S09 pattern instead of inventing a second one; generic record components reused.
- [ ] No duplication between web and API paths (shared action functions).
- [ ] Plugin code touches core only through the public surface (1.3).
- [ ] `cargo fmt`, clippy with `-D warnings`, `types:check`, `npm run check` all clean in CI; CI run linked.
- [ ] Slice scope respected; docs updated (`DEPLOY.md`, `API.md`, `PLUGINS.md`, this backlog's status) where the slice changes them.

### 5.6 Verdict format
`PASS`, `PASS WITH NOTES` (non-blocking, listed), or `CHANGES REQUIRED` (each item with file, reason and suggested fix). Any failed box in 5.1, or a destructive migration, is always `CHANGES REQUIRED`.

---

## 6. Unverified assumptions (collected)

1. Session read/write API used by `ResolveTenant` (S04).
2. A generic `TenantOwned` trait can use `#[model]` typed column constants; otherwise a macro (S04).
3. Custom (dynamic) validation errors can be returned in the framework's standard error shape (S14).
4. JSON path conditions behave on `jsonb` as documented; production PostgreSQL major version unknown (S01b, S14).
5. An in-crate `ServiceProvider` can be registered with `with_providers` (S29).
6. Whether custom `RequestGuard`s need registering in `with_auth` beyond `Authenticate::via` (S24).
7. A query-count hook is usable in tests (5.2).
8. `cargo clean` clears the custom `build-dir` (4.6).
9. Enhance allows cron or a second persistent process for the website user (O2); wildcard DNS/TLS for subdomains (O1); no Redis (O8).
10. Whether the queue guide requires extra tables (failed jobs, batches) beyond the scaffolded `jobs` migration (S26).
11. Host header can be set per test request, needed only if subdomain tenancy is chosen (O1).
12. Soft deletes have no model-level support (only the `soft_deletes()` column helper was found); if a later framework version adds it, revisit 1.1 "Deletes".

## Decisions recorded (Jon, 2 Dec 2026 02:35 London, Jon Dev Projects chat)
- O1 Tenant resolution supports BOTH. Default host (rusty.morby.org or the chosen primary domain): tenant from the user's session membership. A white-label domain mapped to a tenant implies that tenant, unless the logged-in user's membership resolves to a different tenant (then membership wins). Needs a `tenant_domains` table, resolution in one place (`src/tenancy.rs`), and isolation tests for both paths. Custom-domain DNS/TLS goes via DNS Admin / noc.
- O2 Cron and a second process (queue worker, scheduler) are allowed on Enhance. S26 unblocked.
- O3 Mail uses our own cluster/relays, not Resend.
- O4 New crates `sha2`, `hex`, `csv` approved.
- O5 Mirror the repo to scm.morby.org (needs a noc item).
- O6 SUPERSEDED (Jon, 2 Dec 2026): PostgreSQL, not MariaDB. The MariaDB switch (commit afc8b8e) assumed Enhance had no Postgres, which was wrong. Production: Unix socket `/var/run/postgresql`, fallback TCP 10.169.0.24, DB user `rusty_mo1_crm` (docs/DEPLOY.md). O6 closed. Done in slice S01b.
- O7 Backups: `scripts/backup-db.sh` (S01c): encrypted `pg_dump -Fc`, 7 kept on-server. Scheduler and off-server copy still open.
- O8 Redis available at 127.0.0.1:6379, no password, reachable only inside the site's PHP container (Jon, 02:3x). Use for cache, sessions and queue; database drivers stay as fallback. Not yet enabled on the site.
- Options now open with PostgreSQL (not decided, each needs its own slice and review): `jsonb` with GIN indexes for custom fields (1.2); row-level security policies on tenant tables as a second, database-side tenant fence behind `src/tenancy.rs` (1.1), set per connection from the tenant context [A: needs a per-request `SET` hook on pooled connections, unverified in laravel-rust 0.1.4].
