#!/usr/bin/env bash
# Copies what a lab device needs to run vf-agent --daemon (the agent's source,
# the collector, and the analysis package) to ~/verdeflow on the device. Run it
# on the control-plane machine from anywhere in the repository:
#
#   apps/agent/scripts/sync_to_device.sh mbanyick@dataslingpi
#
# Then on the device: cd ~/verdeflow/apps/agent && cargo build --release
# (and the first time: sudo packaging/install-device-agent.sh --control-plane HOST:PORT;
#  after an update: sudo install -m 0755 target/release/vf-agent /usr/local/bin/ && sudo systemctl restart vf-agent)
set -euo pipefail
DEST="${1:?usage: sync_to_device.sh user@host [remote-dir]}"
REMOTE_DIR="${2:-verdeflow}"
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"
rsync -a --relative --exclude target --exclude __pycache__ --exclude '*.egg-info' \
  apps/agent/ apps/collector/src/ apps/collector/pyproject.toml apps/analysis/src/ apps/analysis/pyproject.toml \
  "$DEST:$REMOTE_DIR/"
echo "synced to $DEST:$REMOTE_DIR"
