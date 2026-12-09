#!/usr/bin/env bash
# Updates vf-agent on a lab device in one step, from the control-plane machine:
#
#   apps/agent/scripts/update_device.sh mbanyick@10.42.0.2
#
# 1. syncs the agent, collector and analysis sources (sync_to_device.sh);
# 2. on the device, runs packaging/update-installed-agent.sh: builds the
#    release binary and, if it differs from the installed one, installs it and
#    restarts the service, then checks that the service is back up.
#
# The agent is not restarted while it is busy (a collector, load generator or
# deployment is running), since that would end the run: wait for the run to
# finish, or pass --force.
#
# Options:
#   --force         restart even if the agent is busy
#   --remote-dir D  the checkout directory on the device (default: verdeflow)
#
# The device was set up once with packaging/install-device-agent.sh. sudo on
# the device asks for its password (the ssh session has a terminal).
set -euo pipefail

usage() { echo "usage: update_device.sh user@host [--force] [--remote-dir DIR]" >&2; exit 2; }
DEST=""
FORCE=""
REMOTE_DIR="verdeflow"
while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE="--force"; shift ;;
    --remote-dir) REMOTE_DIR="${2:?}"; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "unknown option: $1" >&2; usage ;;
    *) [ -z "$DEST" ] || usage; DEST="$1"; shift ;;
  esac
done
[ -n "$DEST" ] || usage
case "$REMOTE_DIR" in *[!A-Za-z0-9._/-]*) echo "--remote-dir: letters, digits, . _ / - only" >&2; exit 2 ;; esac

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD)"
if [ -n "$(git -C "$ROOT" status --porcelain -- apps/agent apps/collector apps/analysis)" ]; then
  COMMIT="$COMMIT+local-changes"
  echo "note: syncing uncommitted changes in apps/agent, apps/collector or apps/analysis" >&2
fi

echo "==> syncing $COMMIT to $DEST:$REMOTE_DIR"
"$ROOT/apps/agent/scripts/sync_to_device.sh" "$DEST" "$REMOTE_DIR"

echo "==> building and installing on $DEST"
ssh -t "$DEST" "bash \"\$HOME/$REMOTE_DIR/apps/agent/packaging/update-installed-agent.sh\" $FORCE '$COMMIT'"
