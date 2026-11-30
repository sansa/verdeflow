# VerdeFlow project status

Updated: 2026-11-30. This file is the tool-neutral handoff for contributors and coding agents. Check GitHub issues and the current branch before acting; this snapshot may be older than an active pull request.

## Decisions in force

- Public monorepo. The Rails control plane is a modular monolith enforced by Packwerk.
- Rails 8.1 is API-only. All project API controllers inherit from `Api::BaseController < ActionController::API`; React will be a separate client.
- PostgreSQL stores control-plane records and the initial experiment data. Solid Cache, Queue, and Cable use PostgreSQL-backed databases.
- Rust is planned for the host agent; Python for meter adapters and analysis. The measurement protocol and scientific core remain open source.
- The documents in `doc/prototype/` describe the former codebase and are historical references.

## Implemented on `main`

- Rails application scaffolded with Rails commands, Packwerk packages, development PostgreSQL Compose service, and a production Compose placeholder.
- Experiment plan, immutable accepted manifest, run, and attempt persistence. The accepted-manifest immutability rule exists in the model and PostgreSQL trigger.
- Apache 2.0 license, research and design documents, security architecture, and issue/branch workflow.

## In progress: issue #20

Branch `feature/20-mb-implement-project-access-control` adds API-only Rails mode, project memberships and role policy, revocable database sessions, scoped personal access tokens, audit events, and project-bound JSON routes. Generated HTML authentication and views have been removed. The branch is not merged; route shapes and client integration are not yet a stable contract.

Current checks: database migration applied locally; 19 Rails tests pass; Packwerk validation, dependency checks, and boundary fixture pass; Zeitwerk eager-load check passes; RuboCop reports no offenses. Rerun these checks after material changes.

## Next work

1. Finish issue #20: review security edge cases, run the complete test and style gates, and open a pull request. Merge after review and CI.
2. Define and implement the manifest API and validation against the agreed experiment contract in its own issue and branch.
3. Build machine identity, attempt grants, agent communication, collectors, and React UI in issue-sized slices. Keep development and production deployment instructions aligned with each component.

## How to resume safely

1. Read `README.md`, this file, `AGENTS.md`, `doc/contributing/GITHUB_WORKFLOW.md`, and the relevant package README or design document.
2. Inspect `git status`, current branch, open PRs, and the chosen GitHub issue's acceptance criteria.
3. Use the repository's issue-linked branch convention. Use Rails generators and commands for Rails scaffolding.
4. Update this file and the relevant README with material changes, tests run, and remaining work. Keep issue and PR descriptions in sync.
