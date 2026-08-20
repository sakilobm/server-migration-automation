#!/bin/bash
###############################################################################
# 02-backup.sh
# RUN THIS ON THE OLD (CURRENT) SERVER, AS ROOT.
#
# Purpose: Create a single, checksummed migration bundle containing:
#  - all MySQL/MariaDB databases (individually dumped)
#  - all web root directories
#  - Apache2 full config
#  - cron jobs (system + all users)
#  - SSL certs
#  - .env files (copied securely, listed separately)
#
# Prereqs: run 01-discover.sh first and read the report.
###############################################################################

set -euo pipefail

BACKUP_ROOT="/root/migration-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_ROOT"/{databases,webroots,apache,php,cron,ssl,env-files}

echo "=============================================================="
echo "Starting Full Backup..."
echo "Backing up to: $BACKUP_ROOT"
echo "=============================================================="

# --- 1. Dump every database individually + Users & Grants -------------------
echo "[1/9] Dumping MySQL/MariaDB databases individually & exporting user credentials..."
if command -v mysql >/dev/null 2>&1; then
  # Record database table counts summary
  echo "  -> Generating database table count summary..."
  mysql -e "SELECT table_schema AS 'Database', COUNT(*) AS 'Tables', ROUND(SUM(data_length+index_length)/1024/1024,2) AS 'Size_MB' FROM information_schema.tables WHERE table_schema NOT IN ('information_schema','performance_schema','sys') GROUP BY table_schema ORDER BY table_schema;" 2>/dev/null > "$BACKUP_ROOT/databases/database-summary.txt" || true

  DBS=$(mysql -N -e "SHOW DATABASES;" 2>/dev/null | grep -Ev "^(information_schema|performance_schema|mysql|sys)$" || true)
  for db in $DBS; do
    tbl_cnt=$(mysql -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$db';" 2>/dev/null || echo "0")
    if [ "$tbl_cnt" -eq 0 ]; then
      echo "  -> Dumping database: $db (⚠️  EMPTY DATABASE ON SOURCE - 0 tables)"
    else
      echo "  -> Dumping database: $db ($tbl_cnt tables)"
    fi
    mysqldump --single-transaction --quick --routines --triggers --events \
      --add-drop-database --databases "$db" 2>/dev/null | gzip > "$BACKUP_ROOT/databases/${db}.sql.gz"
  done

  echo "  -> Exporting complete MySQL user accounts and password hashes..."
  USERS_FILE="$BACKUP_ROOT/databases/users_and_grants.sql"
  echo "-- Generated MySQL User Creation and Grants Export ($(date))" > "$USERS_FILE"

  # Query all non-system users with their authentication strings and plugins
  mysql -N -e "SELECT User, Host, plugin, authentication_string FROM mysql.user WHERE User NOT IN ('root','mysql.sys','mysql.session','mysql.infoschema','debian-sys-maint');" 2>/dev/null | while read -r u h plugin auth; do
    if [ -n "$u" ] && [ -n "$h" ]; then
      echo "     Exporting user: $u@$h (plugin: $plugin)"
      if [ -n "$auth" ] && [ "$auth" != "NULL" ]; then
        echo "CREATE USER IF NOT EXISTS \`$u\`@\`$h\` IDENTIFIED WITH '$plugin' AS '$auth';" >> "$USERS_FILE"
      else
        echo "CREATE USER IF NOT EXISTS \`$u\`@\`$h\`;" >> "$USERS_FILE"
      fi
      # Append all grants for this user
      mysql -N -e "SHOW GRANTS FOR \`$u\`@\`$h\`;" 2>/dev/null | sed 's/$/;/' >> "$USERS_FILE" || true
      echo "" >> "$USERS_FILE"
    fi
  done
  echo "FLUSH PRIVILEGES;" >> "$USERS_FILE"

  # Human readable grants for quick reference
  mysql -N -e "SELECT CONCAT('SHOW GRANTS FOR ''',User,'''@''',Host,''';') FROM mysql.user WHERE User NOT IN ('root','mysql.sys','mysql.session','mysql.infoschema','debian-sys-maint');" 2>/dev/null \
    | mysql -N 2>/dev/null > "$BACKUP_ROOT/databases/grants.txt" || true
else
  echo "  -> mysql client not found, skipping DB backup"
fi

# --- 2. Web roots (edit this list to match what 01-discover.sh found) -------
echo "[2/9] Archiving web root directories..."
WEB_DIRS=(/var/www)
for d in "${WEB_DIRS[@]}"; do
  if [ -d "$d" ]; then
    echo "  -> Archiving $d"
    tar -czf "$BACKUP_ROOT/webroots/$(basename "$d").tar.gz" -C "$(dirname "$d")" "$(basename "$d")"
  fi
done

# --- 3. Apache config ---------------------------------------------------------
echo "[3/9] Archiving Apache2 configuration..."
if [ -d /etc/apache2 ]; then
  tar -czf "$BACKUP_ROOT/apache/apache2-config.tar.gz" -C /etc apache2
fi

# --- 4. PHP config & modules list ---------------------------------------------
echo "[4/9] Archiving PHP configuration and installed extensions list..."
if [ -d /etc/php ]; then
  tar -czf "$BACKUP_ROOT/php/php-config.tar.gz" -C /etc php
fi
if command -v php >/dev/null 2>&1; then
  php -m | sort > "$BACKUP_ROOT/php/php-modules.list"
  dpkg-query -W -f='${Package}=${Version}\n' 2>/dev/null | grep -E '^php' > "$BACKUP_ROOT/php/php-packages.list" || true
  php -r "
  \$settings = ['short_open_tag','max_execution_time','max_input_time','memory_limit','post_max_size','upload_max_filesize','display_errors','date.timezone'];
  foreach(\$settings as \$s) {
    echo \$s . '=' . (ini_get(\$s) === '' ? 'off' : ini_get(\$s)) . PHP_EOL;
  }
  " > "$BACKUP_ROOT/php/php-key-settings.ini" 2>/dev/null || true
fi

# --- 5. Cron jobs -------------------------------------------------------------
echo "[5/9] Backing up system and user crontabs..."
mkdir -p "$BACKUP_ROOT/cron/user-crontabs"
cp /etc/crontab "$BACKUP_ROOT/cron/etc-crontab" 2>/dev/null || true
cp -r /etc/cron.d "$BACKUP_ROOT/cron/cron.d" 2>/dev/null || true
for user in $(cut -f1 -d: /etc/passwd); do
  crontab -l -u "$user" 2>/dev/null > "$BACKUP_ROOT/cron/user-crontabs/${user}.cron" || true
  # remove empty files
  [ -s "$BACKUP_ROOT/cron/user-crontabs/${user}.cron" ] || rm -f "$BACKUP_ROOT/cron/user-crontabs/${user}.cron"
done

# --- 6. SSL certs --------------------------------------------------------------
echo "[6/10] Archiving SSL certificates..."
if [ -d /etc/letsencrypt ]; then
  tar -czf "$BACKUP_ROOT/ssl/letsencrypt.tar.gz" -C /etc letsencrypt
else
  echo "  -> /etc/letsencrypt not found, skipping"
fi

# --- 7. SSH client keys (for GitHub / remote Git repository push access) -----
echo "[7/10] Archiving SSH client identity keys & known_hosts for Git..."
mkdir -p "$BACKUP_ROOT/ssh-client"
if [ -d /root/.ssh ]; then
  # Copy private and public keys and known_hosts (exclude authorized_keys to avoid locking out target server)
  cp /root/.ssh/id_* "$BACKUP_ROOT/ssh-client/" 2>/dev/null || true
  cp /root/.ssh/known_hosts "$BACKUP_ROOT/ssh-client/" 2>/dev/null || true
  cp /root/.ssh/config "$BACKUP_ROOT/ssh-client/" 2>/dev/null || true
  chmod -R 600 "$BACKUP_ROOT/ssh-client" 2>/dev/null || true
  echo "  -> SSH client keys for Git repositories backed up securely."
fi

# --- 8. .env / secret files (copy with restricted permissions) ---------------
echo "[8/10] Copying .env configuration files securely..."
find /var/www -maxdepth 6 -iname ".env" 2>/dev/null | while read -r f; do
  rel=$(echo "$f" | sed 's/\//__/g')
  cp "$f" "$BACKUP_ROOT/env-files/$rel"
done
chmod -R 600 "$BACKUP_ROOT/env-files" 2>/dev/null || true

# --- 9. Checksums manifest (used by verify.sh) --------------------------------
echo "[9/10] Generating SHA256 checksums manifest..."
cd "$BACKUP_ROOT"
find . -type f ! -name "CHECKSUMS.sha256" -exec sha256sum {} \; > CHECKSUMS.sha256
cd - >/dev/null

# --- 10. Final single archive -------------------------------------------------
echo "[10/10] Creating final compressed bundle..."
FINAL_BUNDLE="/root/$(basename "$BACKUP_ROOT").tar.gz"
tar -czf "$FINAL_BUNDLE" -C "$(dirname "$BACKUP_ROOT")" "$(basename "$BACKUP_ROOT")"

echo
echo "=============================================================="
echo "Backup complete."
echo "Bundle: $FINAL_BUNDLE"
echo "Size:   $(du -sh "$FINAL_BUNDLE" | cut -f1)"
echo "This is the ONE file you need to transfer to the new server."
echo "=============================================================="
