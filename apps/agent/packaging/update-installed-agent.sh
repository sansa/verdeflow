#!/usr/bin/env bash
# Runs on the device, from the synced checkout: builds vf-agent and, if the
# binary changed, installs it and restarts the service. Called by
# apps/agent/scripts/update_device.sh over ssh; it can also be run by hand:
#
#   ~/verdeflow/apps/agent/packaging/update-installed-agent.sh [--force] [COMMIT]
#
# The agent is not restarted while it is busy (it has child processes: a
# collector, a load generator or a deployment), since that would end the run;
# --force restarts it anyway. Exit status 3 means "busy, not updated".
set -euo pipefail
FORCE=0
COMMIT="unknown"
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -*) echo "unknown option: $arg" >&2; exit 2 ;;
    *) COMMIT="$arg" ;;
  esac
done

AGENT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# cargo is usually installed per user (rustup) and not on a non-login PATH.
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"
command -v cargo >/dev/null || { echo "cargo not found (install Rust with rustup)" >&2; exit 1; }

cd "$AGENT_DIR"
echo "$COMMIT" > "$AGENT_DIR/../../.synced-commit"
echo "building vf-agent ($COMMIT)…"
cargo build --release --quiet
NEW="$AGENT_DIR/target/release/vf-agent"
INSTALLED="${VF_AGENT_BIN:-/usr/local/bin/vf-agent}"
if [ -x "$INSTALLED" ] && cmp -s "$NEW" "$INSTALLED"; then
  echo "vf-agent is already up to date ($COMMIT); nothing to restart"
  exit 0
fi

PID="$(systemctl show -p MainPID --value vf-agent 2>/dev/null || echo 0)"
if [ "$FORCE" != 1 ] && [ "${PID:-0}" != 0 ] && pgrep -P "$PID" >/dev/null; then
  echo "vf-agent is busy (running a collector, load generator or deployment):" >&2
  pgrep -a -P "$PID" >&2 || true
  echo "the new binary is built but not installed; rerun when the run is over, or pass --force" >&2
  exit 3
fi

sudo install -m 0755 "$NEW" "$INSTALLED"
sudo systemctl restart vf-agent
for _ in $(seq 1 15); do
  systemctl is-active --quiet vf-agent && break
  sleep 1
done
if ! systemctl is-active --quiet vf-agent; then
  echo "vf-agent did not come back up:" >&2
  journalctl -u vf-agent -n 30 --no-pager >&2 || true
  exit 1
fi
echo "vf-agent updated to $COMMIT and running"
journalctl -u vf-agent -n 5 --no-pager || true
