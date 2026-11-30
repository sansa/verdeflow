# Experiment persistence model

This document describes the first Rails persistence slice in issue #19. The
measurement protocol (#3) and portable manifest schema (#4) are still being
defined. The database keeps the manifest document as JSONB and records its
`schema_version` without guessing the final source, workload, meter, or
analysis fields.

| Record | Meaning | Stable identity |
| --- | --- | --- |
| `Experiments::Plan` | A named logical experiment whose requested settings may evolve | `public_id` UUID |
| `Experiments::Manifest` | One version of requested settings within a plan | plan `public_id` plus positive `revision` |
| `Experiments::Run` | One requested research repetition of an accepted manifest | `public_id` UUID and `repetition_index` |
| `Experiments::Attempt` | One execution try for a run; a retry is not a repetition | `public_id` UUID and `sequence` |

Manifest content is a JSON object. Its `content_sha256` is the SHA-256 digest
of the document serialized with [RFC 8785 JSON Canonicalization Scheme](https://www.rfc-editor.org/rfc/rfc8785.html).
The `canonicalization` field records that choice. Key order and equivalent
JSON number serialization cannot change the digest. A draft may be edited;
acceptance records `accepted_at` and makes every subsequent update or delete
fail at both the Rails model and PostgreSQL trigger. `revise!` creates a new
draft with the next revision under a plan row lock. Accepted content is never
rewritten.

Run states are `pending → active → finished | failed | cancelled`, with
`pending → cancelled` also allowed. Attempt states are
`pending → running → succeeded | failed | cancelled`; an attempt can fail or
be cancelled before it starts. A failed attempt may be followed by a new
attempt on the same active run. A new research repetition always creates a
new run. `finished` and `succeeded` describe execution lifecycle only; they
do **not** assert a valid energy measurement. Measurement and acquisition
quality will be recorded by later protocol and analysis work.

PostgreSQL check and uniqueness constraints protect legal values and identities.
The accepted-manifest trigger requires Rails' SQL schema format, so
`db/structure.sql` is committed alongside the migration. Project ownership,
authorization, API endpoints, resource leases, raw evidence, and final quality
classification belong to later issues.
