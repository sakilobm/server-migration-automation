#!/bin/bash
###############################################################################
# 00-config.sh
# Central config for THIS migration. Edit here if IPs/key change — scripts
# 03 and 05 source this automatically as their defaults.
###############################################################################

export OLD_SERVER="root@88.222.241.235"
export NEW_SERVER="root@200.234.37.93"
export SSH_KEY="$HOME/.ssh/id_ed25519sb"
export SSH_PORT="22"

# Quick connectivity check - run this file directly to test both connections:
#   chmod +x 00-config.sh && ./00-config.sh
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "Testing SSH connectivity with key: $SSH_KEY"
  echo
  echo -n "OLD server ($OLD_SERVER): "
  ssh -i "$SSH_KEY" -p "$SSH_PORT" -o ConnectTimeout=5 -o BatchMode=yes "$OLD_SERVER" "echo OK - \$(hostname)" 2>&1 || echo "FAILED"
  echo -n "NEW server ($NEW_SERVER): "
  ssh -i "$SSH_KEY" -p "$SSH_PORT" -o ConnectTimeout=5 -o BatchMode=yes "$NEW_SERVER" "echo OK - \$(hostname)" 2>&1 || echo "FAILED"
fi
