#!/usr/bin/env bash
# Installs vf-agent as an always-on systemd service on a lab device (e.g. a
# Raspberry Pi). Run from the copy synced by apps/agent/scripts/sync_to_device.sh,
# after building it (cargo build --release in ~/verdeflow/apps/agent):
#
#   sudo ~/verdeflow/apps/agent/packaging/install-device-agent.sh --control-plane 10.178.178.62:3000
#
# It asks for the device token (create one on the control plane's Devices page);
# the token is never put on the command line. Options:
#   --control-plane HOST:PORT   the control plane's address (required)
#   --user NAME                 the account the agent runs as (default: the sudo user)
#   --repo-root DIR             the synced checkout (default: this script's checkout)
#   --python PATH               the interpreter the collector uses (default: python3 on PATH)
set -euo pipefail

CONTROL_PLANE=""
RUN_AS="${SUDO_USER:-}"
REPO_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
PYTHON="$(command -v python3 || true)"
while [ $# -gt 0 ]; do
  case "$1" in
    --control-plane) CONTROL_PLANE="$2"; shift 2 ;;
    --user) RUN_AS="$2"; shift 2 ;;
    --repo-root) REPO_ROOT="$2"; shift 2 ;;
    --python) PYTHON="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

[ "$(id -u)" -eq 0 ] || { echo "run with sudo" >&2; exit 2; }
[ -n "$CONTROL_PLANE" ] || { echo "--control-plane HOST:PORT is required" >&2; exit 2; }
[ -n "$RUN_AS" ] || { echo "--user NAME is required (no sudo user found)" >&2; exit 2; }
BIN="$REPO_ROOT/apps/agent/target/release/vf-agent"
[ -x "$BIN" ] || { echo "build it first: (cd $REPO_ROOT/apps/agent && cargo build --release)" >&2; exit 2; }
[ -d "$REPO_ROOT/apps/collector/src" ] || { echo "no collector at $REPO_ROOT/apps/collector (sync it first)" >&2; exit 2; }

read -r -s -p "Device token (vfdev_…): " TOKEN; echo
case "$TOKEN" in vfdev_*) ;; *) echo "that is not a device token" >&2; exit 2 ;; esac

install -m 0755 "$BIN" /usr/local/bin/vf-agent
install -d -m 0755 /etc/verdeflow
umask 077
cat > /etc/verdeflow/vf-agent.env <<ENV
VF_CONTROL_PLANE=$CONTROL_PLANE
VF_AGENT_TOKEN=$TOKEN
VERDEFLOW_PYTHON=$PYTHON
VERDEFLOW_REPO_ROOT=$REPO_ROOT
ENV
chmod 600 /etc/verdeflow/vf-agent.env
sed "s/__USER__/$RUN_AS/" "$REPO_ROOT/apps/agent/packaging/vf-agent.service" > /etc/systemd/system/vf-agent.service
# vcgencmd (the Pi 5 PMIC) needs the video group; deploying the software under
# test (docker compose) needs the docker group.
getent group video >/dev/null && usermod -aG video "$RUN_AS" || true
getent group docker >/dev/null && usermod -aG docker "$RUN_AS" || true

systemctl daemon-reload
systemctl enable --now vf-agent
sleep 3
systemctl --no-pager --lines=5 status vf-agent || true
echo
echo "Installed. Follow it with: journalctl -u vf-agent -f"
