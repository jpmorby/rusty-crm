# Product: multi-tenant, pluggable CRM (Salesforce-class)

## Principles
- Multi-tenant from the first migration: every tenant-owned table has `tenant_id`; all queries go through a tenant scope; tests prove isolation. Shared database and schema; tenant resolved by subdomain or custom domain.
- Metadata-driven objects: standard objects plus tenant-defined custom objects and fields (object_definitions, field_definitions, records with typed columns plus JSON for custom values), so tenants shape the CRM without schema changes.
- Plugins: a `Plugin` trait (manifest, migrations, routes, nav items, object/field registrations, event listeners, settings). Enabled per tenant. Internal plugins first, then a webhook/API route for third parties.
- Security: RBAC (roles, permission sets), field-level and record-level sharing, audit log, SSO later.
- Local file store at `storage/` (shared across releases) for attachments and avatars.

## Salesforce feature map and phases
- P0 Foundation: tenants, users per tenant, roles and permissions, audit log, settings, file store, API tokens.
- P1 Sales Cloud core: Accounts, Contacts, Leads (convert), Opportunities (stages, pipeline kanban), Products and price books, Quotes, Activities (tasks, events, calls), Notes and attachments, Campaigns.
- P2 Productivity: list views and filters, search, reports and dashboards, CSV import/export, duplicate detection, email integration and templates, calendar.
- P3 Automation: workflow rules, approval processes, assignment and escalation rules, scheduled jobs, webhooks, flow-style builder.
- P4 Service Cloud: Cases, queues, SLAs and entitlements, knowledge base, email-to-case, portal.
- P5 Platform: custom objects and fields UI, page layouts, plugin marketplace, REST and GraphQL API, SDK, sandbox and tenant cloning, billing and plans.
- P6 Intelligence: forecasting, lead scoring, AI assistants.

## Delivery rules
Each phase ships as small slices with tests; migrations are additive; release via `main` then `release` (docs/DEPLOY.md).
