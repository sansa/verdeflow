# VerdeFlow control plane

This Rails 8.1 application is the VerdeFlow control plane. It lives inside the
public monorepo at `apps/control_plane` and uses PostgreSQL for its primary
records and the Solid Cache, Queue, and Cable databases. Experiment models and
API routes are tracked in later issues.

## Local setup

Install Ruby 3.3.5 through rbenv, PostgreSQL 14 or newer, and Bundler. Create
a local PostgreSQL role matching your operating system user with database
creation permission, or set `PGHOST`, `PGUSER`, and `PGPASSWORD` for an existing
role. Then run:

```sh
cd apps/control_plane
rbenv local 3.3.5
bundle install
bin/rails db:prepare
bin/rails server
```

`rbenv local` writes the already tracked `.ruby-version`. The app creates four
development databases: primary, cache, queue, and cable. `bin/rails db:prepare`
also applies their generated schemas. Visit `http://localhost:3000/up` for a
boot check. Run `bin/jobs` in a second terminal to process queued jobs.

## Checks

```sh
bin/packwerk validate
bin/packwerk check
script/check_packwerk_boundary
RAILS_ENV=test bin/rails db:prepare test
```

The boundary script creates temporary fixture constants, confirms Packwerk
rejects an undeclared cross-package reference, and removes the fixtures. The
integration smoke test checks the health endpoint and writes through all three
Solid services. No production credentials or Rails master key are committed;
set `SECRET_KEY_BASE` and database credentials in the deployment environment.
