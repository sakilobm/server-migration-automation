#!/bin/bash
###############################################################################
# 01-discover.sh
# RUN THIS ON THE OLD (CURRENT) SERVER, AS ROOT.
#
# Purpose: Auto-detect EVERYTHING running on this server so nothing gets
# missed during migration. Produces a report folder you should read before
# doing anything else. This script is READ-ONLY — it does not change,
# delete, or move anything.
###############################################################################

set -euo pipefail

REPORT_DIR="/root/migration-report-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$REPORT_DIR"
echo "=============================================================="
echo "Starting Discovery Scan..."
echo "Writing discovery report to: $REPORT_DIR"
echo "=============================================================="

# --- 1. OS / kernel info ---------------------------------------------------
echo "[ 1/12] Gathering OS and Kernel information..."
{
  echo "== OS Release =="
  cat /etc/os-release 2>/dev/null || true
  echo
  echo "== Kernel =="
  uname -a
} > "$REPORT_DIR/os-info.txt"

# --- 2. Installed packages (full list, for exact reinstall on new server) --
echo "[ 2/12] Inventoring installed packages and exact versions..."
dpkg --get-selections | grep -v deinstall > "$REPORT_DIR/packages.list"
dpkg-query -W -f='${Package}=${Version}\n' > "$REPORT_DIR/packages-with-versions.list"

{
  echo "== Apache2 =="
  apache2 -v 2>/dev/null || dpkg -l | grep -w apache2 || true
  echo
  echo "== MySQL/MariaDB =="
  mysql --version 2>/dev/null || dpkg -l | grep -Ew "mysql-server|mariadb-server" || true
  echo
  echo "== PHP (if used) =="
  php -v 2>/dev/null | head -1 || echo "not installed"
} > "$REPORT_DIR/critical-versions.txt"

# --- 3. Running / enabled services -----------------------------------------
echo "[ 3/12] Checking running and enabled systemd services..."
systemctl list-units --type=service --state=running --no-pager > "$REPORT_DIR/services-running.txt"
systemctl list-unit-files --type=service --state=enabled --no-pager > "$REPORT_DIR/services-enabled.txt"

# --- 4. Apache2 config -------------------------------------------------------
echo "[ 4/12] Backing up Apache2 configurations..."
if command -v apache2ctl >/dev/null 2>&1; then
  {
    echo "== Enabled Sites =="
    ls -la /etc/apache2/sites-enabled/ 2>/dev/null || true
    echo
    echo "== Enabled Modules =="
    apache2ctl -M 2>/dev/null || true
    echo
    echo "== Virtual Host Summary (apache2ctl -S) =="
    apache2ctl -S 2>/dev/null || true
  } > "$REPORT_DIR/apache-config.txt"
  cp -r /etc/apache2 "$REPORT_DIR/apache2-full-config" 2>/dev/null || true
fi

# --- 5. Cron jobs: system-wide AND every single user ------------------------
echo "[ 5/12] Inspecting system and user crontabs..."
{
  echo "== /etc/crontab =="
  cat /etc/crontab 2>/dev/null || true
  echo
  echo "== /etc/cron.d/ =="
  for f in /etc/cron.d/*; do
    if [ -f "$f" ]; then
      echo "--- $f ---"
      cat "$f"
    fi
  done 2>/dev/null || true
  echo
  echo "== /etc/cron.{hourly,daily,weekly,monthly} =="
  ls -la /etc/cron.hourly /etc/cron.daily /etc/cron.weekly /etc/cron.monthly 2>/dev/null || true
  echo
  echo "== Per-user crontabs =="
  for user in $(cut -f1 -d: /etc/passwd); do
    crontab_out=$(crontab -l -u "$user" 2>/dev/null || true)
    if [ -n "$crontab_out" ]; then
      echo "--- user: $user ---"
      echo "$crontab_out"
      echo
    fi
  done
  echo
  echo "== Systemd timers =="
  systemctl list-timers --all --no-pager 2>/dev/null || true
} > "$REPORT_DIR/cron-full.txt"

# --- 6. MySQL/MariaDB: databases, sizes, users & tables -----------------------
echo "[ 6/12] Checking MySQL/MariaDB database inventory..."
if command -v mysql >/dev/null 2>&1; then
  {
    echo "== Databases =="
    mysql -e "SHOW DATABASES;" 2>/dev/null || echo "(could not connect - check credentials, root may need sudo mysql or ~/.my.cnf)"
    echo
    echo "== Table Counts & Sizes per Database =="
    mysql -e "SELECT table_schema AS 'Database', COUNT(*) AS 'Tables', ROUND(SUM(data_length+index_length)/1024/1024,2) AS 'Size_MB' FROM information_schema.tables WHERE table_schema NOT IN ('information_schema','performance_schema','sys') GROUP BY table_schema ORDER BY table_schema;" 2>/dev/null || true
    echo
    echo "== Empty Databases (0 tables) =="
    mysql -N -e "SELECT s.schema_name FROM information_schema.schemata s LEFT JOIN information_schema.tables t ON s.schema_name = t.table_schema WHERE s.schema_name NOT IN ('information_schema','performance_schema','sys','mysql') GROUP BY s.schema_name HAVING COUNT(t.table_name) = 0;" 2>/dev/null | while read -r emptydb; do
      echo "  ⚠️ $emptydb is EMPTY (0 tables)"
    done || true
    echo
    echo "== Users, Hosts & Authentication Plugins =="
    mysql -e "SELECT User, Host, plugin, authentication_string != '' AS has_password FROM mysql.user ORDER BY User;" 2>/dev/null || true
  } > "$REPORT_DIR/mysql-inventory.txt"
fi

# --- 7. Web root directories (typical locations) -----------------------------
echo "[ 7/12] Calculating web root directory sizes & upload permissions..."
{
  echo "== /var/www contents and sizes =="
  du -sh /var/www/* 2>/dev/null || true
  echo
  echo "== Detected Upload Directories & Permissions =="
  find /var/www -type d \( -name "uploads" -o -name "upload" -o -name "media" -o -name "images" \) -exec ls -ld {} \; 2>/dev/null || true
  echo
  echo "== Other common web roots =="
  for d in /srv/www /home/*/public_html /home/*/htdocs; do
    [ -d "$d" ] && du -sh "$d" 2>/dev/null
  done
} > "$REPORT_DIR/web-roots.txt"

# --- 8. .env files (contains DB creds, API keys — handle securely) ----------
echo "[ 8/12] Searching for .env configuration files..."
find /var/www /srv /home -xdev -maxdepth 6 -iname ".env" 2>/dev/null > "$REPORT_DIR/env-files-found.txt" || true

# --- 9. SSL certs -------------------------------------------------------------
echo "[ 9/12] Checking SSL certificate paths..."
{
  echo "== Let's Encrypt certs =="
  ls -la /etc/letsencrypt/live/ 2>/dev/null || echo "none found"
} > "$REPORT_DIR/ssl-certs.txt"

# --- 10. Firewall rules --------------------------------------------------------
echo "[10/12] Inspecting firewall and security rules..."
{
  echo "== UFW status =="
  ufw status verbose 2>/dev/null || echo "ufw not active/installed"
  echo
  echo "== iptables (raw) =="
  iptables-save 2>/dev/null || true
} > "$REPORT_DIR/firewall.txt"

# --- 11. Node/PHP/Python runtime versions (common app stacks) -----------------
echo "[11/12] Checking runtime component versions & PHP configuration..."
{
  echo "PHP:      $(php -v 2>/dev/null | head -1 || echo 'not installed')"
  echo "Node:     $(node -v 2>/dev/null || echo 'not installed')"
  echo "NPM:      $(npm -v 2>/dev/null || echo 'not installed')"
  echo "Python:   $(python3 -V 2>/dev/null || echo 'not installed')"
  echo "Composer: $(COMPOSER_ALLOW_SUPERUSER=1 composer -V --no-interaction < /dev/null 2>/dev/null || echo 'not installed')"
  echo
  if command -v php >/dev/null 2>&1; then
    echo "== Active PHP Modules =="
    php -m | sort
    echo
    echo "== Key PHP Configuration Directives =="
    php -r "
    \$settings = [
      'short_open_tag', 'max_execution_time', 'max_input_time', 'memory_limit',
      'post_max_size', 'upload_max_filesize', 'max_file_uploads', 'max_input_vars',
      'display_errors', 'date.timezone', 'session.gc_maxlifetime', 'file_uploads',
      'allow_url_fopen', 'opcache.enable'
    ];
    foreach(\$settings as \$s) {
      echo str_pad(\$s, 25) . ' = ' . (ini_get(\$s) === '' ? 'empty/off' : ini_get(\$s)) . PHP_EOL;
    }
    "
    echo
    echo "== Installed PHP Debian Packages =="
    dpkg-query -W -f='${Package}=${Version}\n' 2>/dev/null | grep -E '^php' || true
  fi
} > "$REPORT_DIR/runtimes.txt"

# --- 12. Listening ports (helps confirm nothing else is running) --------------
echo "[12/12] Auditing active network listening ports..."
ss -tulpn > "$REPORT_DIR/listening-ports.txt" 2>/dev/null || netstat -tulpn > "$REPORT_DIR/listening-ports.txt" 2>/dev/null || true

# --- Bundle it all up ----------------------------------------------------------
echo "Packaging discovery report archive..."
tar -czf "${REPORT_DIR}.tar.gz" -C "$(dirname "$REPORT_DIR")" "$(basename "$REPORT_DIR")"

echo
echo "=============================================================="
echo "DONE. Review this folder carefully before proceeding:"
echo "  $REPORT_DIR"
echo "Bundled copy: ${REPORT_DIR}.tar.gz"
echo
echo "IMPORTANT: env-files-found.txt lists files containing secrets."
echo "Those are NOT copied by this script — handle them manually/securely."
echo "=============================================================="
