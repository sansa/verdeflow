#!/usr/bin/env bash
# Live end-to-end: a real vf-agent process drives one attempt against a running
# control plane, and the attempt advances to `succeeded` over HTTP.
#
# Prerequisites:
#   - the Rust binary is built:   (cd apps/agent && cargo build --bin vf-agent)
#   - the control plane dev DB is up and migrated (see apps/control_plane/README.md)
#   - a control plane server is running on $HOST:$PORT (bin/rails server -p 3000)
#     with the same PG env this script uses.
#
# Usage: HOST=127.0.0.1 PORT=3000 apps/agent/scripts/live_e2e.sh
set -euo pipefail

HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-3000}"
MACHINE="reg:host/pi-01"
REPO_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
AGENT_BIN="$REPO_ROOT/apps/agent/target/debug/vf-agent"
CP_DIR="$REPO_ROOT/apps/control_plane"

echo "==> set up a run and issue a target grant"
SETUP="$(cd "$CP_DIR" && bin/rails runner '
  project = Project.create!(name: "live-e2e-#{Time.now.to_i}")
  m = Experiments::Plan.create!(project: project, title: "live-e2e")
        .manifests.create!(revision: 1, schema_version: "0.1.0", content: {"x"=>1})
  m.accept!
  run = m.start_repetition!(index: 1)
  att = run.start_attempt!
  res = Resources::Reservation.create!(held_by: "run:#{run.public_id}", state: "active", project: project)
  lease = res.acquire_lease!(ttl: 1.hour)
  _g, secret = lease.issue_grant!(machine_identity: "reg:host/pi-01", role: "target",
    attempt_ref: att.public_id, resource_refs: ["reg:host/pi-01"], operations: %w[prepare start stop complete], ttl: 1.hour)
  puts "ATTEMPT=#{att.public_id}"
  puts "SECRET=#{secret}"
' 2>/dev/null | grep -E '^(ATTEMPT|SECRET)=')"
ATTEMPT="$(echo "$SETUP" | sed -n 's/^ATTEMPT=//p')"
SECRET="$(echo "$SETUP" | sed -n 's/^SECRET=//p')"
echo "    attempt=$ATTEMPT"

echo "==> run the real vf-agent against $HOST:$PORT"
"$AGENT_BIN" --host "$HOST" --port "$PORT" --attempt "$ATTEMPT" --grant "$SECRET" --machine "$MACHINE"

echo "==> verify the attempt reached succeeded"
STATE="$(cd "$CP_DIR" && bin/rails runner "print Experiments::Attempt.find_by(public_id: '$ATTEMPT').state" 2>/dev/null)"
echo "    attempt state: $STATE"
[ "$STATE" = "succeeded" ] || { echo "FAIL: expected succeeded"; exit 1; }
echo "OK: live agent loop advanced the attempt to succeeded"
