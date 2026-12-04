#!/usr/bin/env bash
# Remote connection check: proves that vf-agent on another machine (e.g. the
# Raspberry Pi) can reach this control plane, authenticate with an attempt
# grant, and drive an attempt to `succeeded` over the LAN.
#
# Run on the control-plane host (with the dev DB env set, as for bin/rails):
#   apps/agent/scripts/remote_check.sh [machine-identity]   # default reg:host/pi-01
# It prints the command to run on the remote machine, then waits (up to 10 min)
# for the attempt to finish. The control plane must listen on the LAN
# (bin/rails server -b 0.0.0.0 -p 3000) and the port must be reachable.
set -euo pipefail

MACHINE="${1:-reg:host/pi-01}"
PORT="${PORT:-3000}"
CP_HOST="${CP_HOST:-$(hostname -I | awk '{print $1}')}"
REPO_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
CP_DIR="$REPO_ROOT/apps/control_plane"

echo "==> issuing a target grant for $MACHINE (test project \"remote-check-…\")"
ERR_LOG="$(mktemp)"
trap 'rm -f "$ERR_LOG"' EXIT
SETUP="$(cd "$CP_DIR" && MACHINE="$MACHINE" bin/rails runner '
  machine = ENV.fetch("MACHINE")
  project = Project.create!(name: "remote-check-#{Time.now.strftime("%Y%m%d-%H%M%S")}")
  m = Experiments::Plan.create!(project: project, title: "remote connection check")
        .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "x" => 1 })
  m.accept!
  run = m.start_repetition!(index: 1)
  att = run.start_attempt!
  res = Resources::Reservation.create!(held_by: "run:#{run.public_id}", state: "active", project: project)
  lease = res.acquire_lease!(ttl: 1.hour)
  _g, secret = lease.issue_grant!(machine_identity: machine, role: "target", attempt_ref: att.public_id,
    resource_refs: [ machine ], operations: RunStarter::ROLE_OPERATIONS.fetch("target"), ttl: 1.hour)
  puts "ATTEMPT=#{att.public_id}"
  puts "SECRET=#{secret}"
' 2>"$ERR_LOG" | grep -E '^(ATTEMPT|SECRET)=' || true)"
ATTEMPT="$(echo "$SETUP" | sed -n 's/^ATTEMPT=//p')"
SECRET="$(echo "$SETUP" | sed -n 's/^SECRET=//p')"
if [ -z "$ATTEMPT" ] || [ -z "$SECRET" ]; then
  echo "FAIL: could not issue a grant. bin/rails runner said:"
  grep -vE '^[[:space:]]+from ' "$ERR_LOG" | head -3 | cut -c1-220 | sed 's/^/    /'
  echo "Set the same database environment you use for bin/rails (PGHOST, PGPORT, PGUSER, PGPASSWORD) and check the dev DB is up."
  exit 1
fi

cat <<EOF

==> on the remote machine, run (the grant expires in 1 hour):

    curl -s http://$CP_HOST:$PORT/up && echo " <- control plane reachable"
    export VF_AGENT_GRANT='$SECRET'
    ./vf-agent --host $CP_HOST --port $PORT --attempt $ATTEMPT --machine $MACHINE --workload-seconds 10

==> waiting for attempt $ATTEMPT ...
EOF

STATE=""
for _ in $(seq 1 120); do
  STATE="$(cd "$CP_DIR" && bin/rails runner "print Experiments::Attempt.find_by(public_id: '$ATTEMPT').state" 2>/dev/null)"
  case "$STATE" in succeeded|failed|cancelled) break ;; esac
  sleep 5
done
echo "    attempt state: $STATE"
[ "$STATE" = "succeeded" ] || { echo "FAIL: expected succeeded"; exit 1; }
echo "OK: $MACHINE reached the control plane and drove the attempt to succeeded"
