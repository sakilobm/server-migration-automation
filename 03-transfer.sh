#!/bin/bash
###############################################################################
# 03-transfer.sh
# RUN THIS ON THE OLD SERVER (it pushes to the new server via SSH).
#
# Defaults are pre-filled for your setup (old: 88.222.241.235, new:
# 200.234.37.93, key: ~/.ssh/id_ed25519sb) via 00-config.sh. Override any of
# them with arguments if needed.
#
# Usage: ./03-transfer.sh <bundle-path> [new-server-user@ip] [ssh-port] [key-path]
# Example (using defaults): ./03-transfer.sh /root/migration-backup-20260817.tar.gz
###############################################################################

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$SCRIPT_DIR/00-config.sh" ] && source "$SCRIPT_DIR/00-config.sh"

BUNDLE="${1:?Usage: $0 <bundle-path> [user@new-server-ip] [ssh-port] [key-path]}"
DEST="${2:-${NEW_SERVER:?No new server set - pass as arg or edit 00-config.sh}}"
PORT="${3:-${SSH_PORT:-22}}"
KEY="${4:-${SSH_KEY:-}}"

SSH_OPTS=(-p "$PORT")
RSYNC_SSH="ssh -p $PORT"
if [ -n "$KEY" ]; then
  SSH_OPTS+=(-i "$KEY")
  RSYNC_SSH="ssh -p $PORT -i $KEY"
fi

if [ ! -f "$BUNDLE" ]; then
  echo "Bundle not found: $BUNDLE"
  exit 1
fi

echo "Source (old):      $(hostname)"
echo "Destination (new): $DEST"
echo "SSH key:            ${KEY:-<default agent/config>}"
echo

LOCAL_SUM=$(sha256sum "$BUNDLE" | awk '{print $1}')
echo "Local checksum: $LOCAL_SUM"

echo "Transferring to $DEST:/root/ via rsync (resumable)..."
rsync -avz --progress -e "$RSYNC_SSH" "$BUNDLE" "$DEST:/root/"

echo "Verifying checksum on remote server..."
REMOTE_SUM=$(ssh "${SSH_OPTS[@]}" "$DEST" "sha256sum /root/$(basename "$BUNDLE") | awk '{print \$1}'")
echo "Remote checksum: $REMOTE_SUM"

if [ "$LOCAL_SUM" == "$REMOTE_SUM" ]; then
  echo "=============================================================="
  echo "Transfer verified OK. Checksums match."
  echo "Now run 04-restore.sh ON THE NEW SERVER (200.234.37.93)."
  echo "=============================================================="
else
  echo "!! CHECKSUM MISMATCH - do not proceed. Re-run transfer. !!"
  exit 1
fi
