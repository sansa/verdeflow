# VerdeFlow control plane

This Rails 8.1 application is the VerdeFlow control plane. It lives inside the
public monorepo at `apps/control_plane` and uses PostgreSQL for its primary
records and the Solid Cache, Queue, and Cable databases. It runs in API-only
mode: public controllers inherit from `Api::BaseController < ActionController::API`.
The React client is a separate future application. Experiment persistence is
implemented; project authorization and initial JSON API routes were added in
issue [#20](https://github.com/sansa/verdeflow/issues/20).

## API shape in the current branch

- `GET /api/csrf` returns a token for browser requests. Browser login and
  mutations use the `X-CSRF-Token` header and an encrypted session cookie.
- `POST /api/session` and `DELETE /api/session` create and revoke browser sessions.
- Project routes under `/api/projects/:project_id` expose project metadata,
  membership management, scoped personal access tokens, and project-bound
  manifest, run, and artifact metadata.
- Experiment submission and inspection: create a plan (`POST plans`), submit a
  draft manifest (`POST manifests`, idempotent on identical content), accept it
  (`POST manifests/:id/accept`), start a research repetition and its first
  attempt (`POST manifests/:id/runs`, idempotent on `repetition_index`, returns
  stable run and attempt identifiers), list and inspect plans/manifests/runs
  (paginated with `page`/`per_page`), and cancel a run (`PATCH runs/:id`).
  Manifest submission validates the manifest `schema_version`.
- Bearer tokens use `Authorization: Bearer <token>`. Their project, scopes,
  expiry, and revocation are checked on each request. The secret appears only
  in the creation response.

The request, response, error, and pagination shapes are documented in
[`doc/openapi.yaml`](doc/openapi.yaml) (OpenAPI 3.1). Manifest content follows
[`schemas/v0.1/manifest.schema.json`](../../schemas/v0.1/manifest.schema.json);
this slice validates the `schema_version` and leaves full JSON Schema validation
to a later reconciliation step.

## Raw artifacts and object storage

Raw meter and execution evidence is stored in an S3-compatible object store;
local development runs MinIO from `compose.dev.yml` (console at
`http://localhost:9001`). An artifact is declared against its run, attempt,
declared byte size, and SHA-256 checksum (`POST runs/:run_id/artifacts`,
returning a `storage_key`), then finalized (`POST artifacts/:id/seal`). Sealing
verifies the delivered size and checksum: a truncated, oversized, or mismatched
upload is recorded `rejected` and is never usable as evidence
(`Experiments::Artifact.usable_as_evidence` returns only `sealed` records). The
control plane owns the record and integrity verdict; wiring the actual
signed-URL byte transfer through the object store is a follow-up.

The current routes are an initial foundation, not a stable public API contract.
See the [shared project status](../../doc/PROJECT_STATUS.md) before
building a client against them.

## Local setup

Install Ruby 3.3.5 through rbenv, Bundler, Docker Compose, and PostgreSQL 16
client tools (`pg_dump` and `psql`) on your host. The SQL schema preserves the
accepted-manifest database trigger. From the
repository root, start the development PostgreSQL 16 container and wait for
its health check:

```sh
docker compose -f compose.dev.yml up -d --wait postgres
```

Rails runs on the host. Use the same local-only password as the Compose file,
or set `VERDEFLOW_DEV_DB_PASSWORD` before starting Compose and set
`PGPASSWORD` to that value. Then run:

```sh
cd apps/control_plane
rbenv local 3.3.5
bundle install
# On macOS with Homebrew PostgreSQL 16, put its client tools on PATH:
export PATH="$(brew --prefix postgresql@16)/bin:$PATH"
export PGHOST=127.0.0.1 PGPORT=55432 PGUSER=verdeflow PGPASSWORD=verdeflow_dev
bin/rails db:prepare
bin/rails server
```

`rbenv local` writes the already tracked `.ruby-version`. The app creates four
development databases: primary, cache, queue, and cable. `bin/rails db:prepare`
also applies their generated schemas. Visit `http://localhost:3000/up` for a
boot check. Run `bin/jobs` in a second terminal to process queued jobs.
The PostgreSQL port is bound to localhost; set `VERDEFLOW_DEV_DB_PORT` before
starting Compose and match it with `PGPORT` if port 55432 is unavailable.
`docker compose -f compose.dev.yml down` stops the container and retains its
named database volume.

[`compose.prod.yml`](../../compose.prod.yml) is a configuration placeholder for
the future Kubernetes deployment, not the production runtime. The required
Kubernetes work is listed in [`deploy/kubernetes/README.md`](../../deploy/kubernetes/README.md).

## Accounts, members, and invitations

A project maintainer manages members from the UI's **Members** page. Adding an
email that already has an account makes it a member immediately. For anyone else
the page offers an **invitation**, which works like this:

- **The link:** shown once to the maintainer and also emailed when delivery
  works. It is valid for 7 days and works once.
- **Accepting:** the invitee sets a password of at least 12 characters, which
  creates the account, joins the project, and signs them in.
- **Secrecy:** only a SHA-256 of the secret is stored. The secret travels in the
  link's `#fragment` and in request bodies, never in a request path.
  - Request logs filter it.
  - Development logs every email body at debug level, invitation links included.
  - Production logs at `info`, where email bodies are not written.
- **Link base URL:** set by `VERDEFLOW_UI_URL` (default `http://localhost:5173`).
- **Email status:** with SMTP unconfigured, the API reports the email as
  `unconfirmed`, and the maintainer shares the link directly.

**Roles:**
- **Viewer:** reads.
- **Researcher:** creates plans and changes only the plans they created, along
  with those plans' manifests, runs, evidence, and results.
- **Project maintainer:** changes any plan and manages members.
- **Lab operator:** needs approval by a system admin.
- **System admin:** manages every account from the UI's **Users** page: approving
  lab operators, granting admin, and disabling or re-enabling accounts. Disabling
  ends the account's sessions and revokes its tokens, and accounts are never
  deleted, so audit history keeps its actors. An admin cannot demote or disable
  themselves, and the installation always keeps an active system admin.

**Account page:** each user changes their password there (ending their other
sessions), sees and ends their sessions, and creates per-project personal access
tokens for the CLI. The secret is shown once, tokens last at most 90 days, and
their scopes never exceed the user's role.

**Forgotten passwords:** these use an emailed link to `/reset-password#<token>`.
The token goes in the request body, and completing a reset ends every session and
revokes every token.

### Coordination watchdog

The `bin/jobs` worker also runs a recurring watchdog (`config/recurring.yml`, every 30 s) that fails agent attempts whose participants go silent, releases their reservation, and quarantines a channel whose cleanup is uncertain. Its thresholds are plain settings, since they are not secrets:
- `VERDEFLOW_WATCHDOG_GRACE_S` (default 120): the grace after a running attempt's measurement window;
- `VERDEFLOW_WATCHDOG_READY_TIMEOUT_S` (default 600): how long a pending attempt may wait for its participants.

See [`doc/protocol/CROSS_HOST_COORDINATION.md`](../../doc/protocol/CROSS_HOST_COORDINATION.md) §7.

### Secrets: Rails credentials

Keys and secrets live only in **per-environment Rails credentials**. These are
`config/credentials/<env>.yml.enc` plus `<env>.key` (or `RAILS_MASTER_KEY`), and
both are gitignored: every installation generates and owns its own, and none are
committed.

- **What `bin/setup-credentials <env>` does:** creates the key if missing, then
  adds any missing `secret_key_base` and Active Record encryption keys
  (`active_record_encryption.primary_key`, `deterministic_key`,
  `key_derivation_salt`). It never overwrites an existing value.
- **Development and test:** `bin/setup` runs it for both, and CI runs it for
  `test`.
- **Production:** run `bin/setup-credentials production` once, keep
  `production.key` in your secret manager, and supply it as `RAILS_MASTER_KEY`.
  Add deployment secrets with `bin/rails credentials:edit --environment production`.
- **Key loss:** losing an environment's key loses its encrypted values, including
  the stored SMTP password, which the Settings page then asks you to re-enter.

### Email

A system admin configures outgoing mail on the UI's **Settings** page: SMTP host,
port, STARTTLS, username, password, authentication, HELO domain, and sender, plus
a **Send test email** button.

- **When it applies:** saved settings take effect immediately (resolved per
  message by `OutgoingMail`) and take precedence over the server configuration.
- **The password:** encrypted with Active Record encryption (keys in credentials),
  write-only in the API, and never logged or audited.

Without saved settings, mail falls back to the environment's credentials
(`config/initializers/mail_delivery.rb`):

```yaml
smtp:
  address: smtp.lab.example   # enables SMTP delivery when set
  port: 587                   # STARTTLS
  user_name: mailer           # optional
  password: ...               # optional
  authentication: plain       # plain | login | cram_md5
  domain: lab.example         # optional HELO domain
mail_from: "VerdeFlow <no-reply@lab.example>"
```

`VERDEFLOW_UI_URL` (not a secret; default `http://localhost:5173`) is the base
URL of the web UI used in links.

**Delivery status:** with either kind of configuration, delivery errors are
raised, so invitations and test emails report `sent` or `failed`. With neither,
production sends nothing: invitations report `unconfirmed`, and password resets
cannot be delivered.

## Checks

```sh
bin/packwerk validate
bin/packwerk check
script/check_packwerk_boundary
bin/rails zeitwerk:check
RAILS_ENV=test bin/rails db:prepare
RAILS_ENV=test bin/rails test
```

The boundary script creates temporary fixture constants, confirms Packwerk
rejects an undeclared cross-package reference, and removes the fixtures. The
integration smoke test checks the health endpoint and writes through all three
Solid services. No credentials or keys are committed: production
creates its own credentials with `bin/setup-credentials production` and supplies
`RAILS_MASTER_KEY`, plus database URLs, in the deployment environment.
