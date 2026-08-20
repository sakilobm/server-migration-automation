#!/bin/bash
###############################################################################
# 05-verify.sh
# RUN THIS FROM YOUR LOCAL MACHINE (needs SSH access to both servers).
#
# Defaults are pre-filled for your setup via 00-config.sh:
#   old: root@88.222.241.235   new: root@200.234.37.93   key: ~/.ssh/id_ed25519sb
#
# Usage: ./05-verify.sh [old-user@old-ip] [new-user@new-ip] [ssh-port] [key-path]
# Example (using defaults): ./05-verify.sh
###############################################################################

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$SCRIPT_DIR/00-config.sh" ] && source "$SCRIPT_DIR/00-config.sh"

OLD="${1:-${OLD_SERVER:?No old server set - pass as arg or edit 00-config.sh}}"
NEW="${2:-${NEW_SERVER:?No new server set - pass as arg or edit 00-config.sh}}"
PORT="${3:-${SSH_PORT:-22}}"
KEY="${4:-${SSH_KEY:-}}"

SSH_OPTS=(-p "$PORT" -o ConnectTimeout=8)
[ -n "$KEY" ] && SSH_OPTS+=(-i "$KEY")

compare() {
  local label="$1" cmd="$2"
  echo "== $label =="
  local old_out new_out
  old_out=$(ssh "${SSH_OPTS[@]}" "$OLD" "$cmd" 2>/dev/null || echo "ERROR")
  new_out=$(ssh "${SSH_OPTS[@]}" "$NEW" "$cmd" 2>/dev/null || echo "ERROR")
  if [ "$old_out" == "$new_out" ]; then
    echo "  MATCH ($old_out)"
  else
    echo "  MISMATCH:"
    echo "    old: $old_out"
    echo "    new: $new_out"
  fi
  echo
}

echo "Comparing old ($OLD) vs new ($NEW)..."
echo

compare "Database count" \
  "mysql -N -e 'SHOW DATABASES;' 2>/dev/null | grep -Ev '^(information_schema|performance_schema|mysql|sys)\$' | wc -l"

compare "Database table counts per DB" \
  "mysql -N -e \"SELECT CONCAT(table_schema, ':', COUNT(*)) FROM information_schema.tables WHERE table_schema NOT IN ('information_schema','performance_schema','sys','mysql') GROUP BY table_schema ORDER BY table_schema;\" 2>/dev/null"

compare "MySQL user accounts list" \
  "mysql -N -e \"SELECT CONCAT(User, '@', Host) FROM mysql.user WHERE User NOT IN ('mysql.infoschema','mysql.session','mysql.sys') ORDER BY User, Host;\" 2>/dev/null"

compare "Web root file count (/var/www)" \
  "find /var/www -type f 2>/dev/null | wc -l"

compare "Apache enabled sites count" \
  "ls /etc/apache2/sites-enabled/ 2>/dev/null | wc -l"

compare "Cron: total user crontabs present" \
  "for u in \$(cut -f1 -d: /etc/passwd); do crontab -l -u \$u 2>/dev/null; done | grep -c . || true"

compare "Apache running status" \
  "systemctl is-active apache2 2>/dev/null || echo 'inactive'"

compare "MySQL/MariaDB running status" \
  "systemctl is-active mysql 2>/dev/null || systemctl is-active mariadb 2>/dev/null || echo 'inactive'"

compare "Apache2 exact version" \
  "dpkg-query -W -f='\${Version}' apache2 2>/dev/null"

compare "MySQL / MariaDB server exact version" \
  "dpkg-query -W -f='\${Version}' mysql-server 2>/dev/null || dpkg-query -W -f='\${Version}' mariadb-server 2>/dev/null || true"

compare "PHP exact version" \
  "php -v 2>/dev/null | head -1 || echo 'not installed'"

compare "PHP active modules list" \
  "php -m 2>/dev/null | sort | tr '\n' ' '"

compare "PHP short_open_tag directive" \
  "php -r 'echo ini_get(\"short_open_tag\") ? \"On\" : \"Off\";' 2>/dev/null || echo 'N/A'"

compare "PHP date.timezone directive" \
  "php -r 'echo ini_get(\"date.timezone\");' 2>/dev/null || echo 'N/A'"

compare "Ubuntu release" \
  "lsb_release -rs 2>/dev/null || true"

echo "=============================================================="
echo "Live HTTP Smoke Test (Direct Request to New Server):"
NEW_IP=$(echo "$NEW" | sed 's/.*@//')
SMOKE_STATUS=$(curl -s -o /dev/null -w "%{http_code}" --resolve "maanbumigumakkal.com:443:${NEW_IP}" "https://maanbumigumakkal.com/" 2>/dev/null || echo "FAILED")
echo "  -> https://maanbumigumakkal.com/ HTTP Status: $SMOKE_STATUS"

echo ""
echo "💡 IMPORTANT VERIFICATION TIPS:"
echo "  1. If web pages appear empty or stale in your browser after migration,"
echo "     perform a HARD REFRESH (Ctrl + Shift + R) or test in an INCOGNITO window."
echo "  2. A file count mismatch doesn't always mean an error (new server may have"
echo "     fewer temp/cache files or session data), but database and table counts should match."
echo "=============================================================="
