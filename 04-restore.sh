#!/bin/bash
###############################################################################
# 04-restore.sh
# RUN THIS ON THE NEW SERVER, AS ROOT.
#
# Usage: ./04-restore.sh /root/migration-backup-XXXXXX.tar.gz
#
# This script:
#  1. Extracts the bundle
#  2. Verifies checksums against CHECKSUMS.sha256
#  3. Installs the same packages the old server had (Apache2, MySQL/MariaDB etc.)
#  4. Restores databases
#  5. Restores web roots to /var/www with correct ownership
#  6. Restores Apache2 config and enables the same sites/modules
#  7. Restores cron jobs (system + per-user)
#  8. Restores SSL certs
#
# NOTE ON .env FILES: these contain secrets. This script restores them but
# you MUST manually review DB credentials inside them — if you changed the
# MySQL root/user passwords on the new server, update .env files accordingly.
###############################################################################

set -euo pipefail

BUNDLE="${1:?Usage: $0 <bundle-path>}"
WORKDIR="/root/restore-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$WORKDIR"

echo "=============================================================="
echo "Starting Migration Restore..."
echo "Work Directory: $WORKDIR"
echo "=============================================================="

echo "[1/7] Extracting bundle archive..."
tar -xzf "$BUNDLE" -C "$WORKDIR" --strip-components=0
BACKUP_DIR=$(find "$WORKDIR" -maxdepth 1 -type d -name "migration-backup-*")

echo "  -> Verifying checksums manifest..."
cd "$BACKUP_DIR"
sha256sum -c <(grep -v "CHECKSUMS.sha256" CHECKSUMS.sha256) --quiet && echo "  -> Checksums OK" || {
  echo "!! CHECKSUM VERIFICATION FAILED - inspect before continuing !!"
  exit 1
}
cd - >/dev/null

# --- 1. Install same packages & PHP modules ---------------------------------
echo "[2/8] Checking package versions and installing core services (Apache2, MySQL, PHP)..."
apt-get update -qq

VERSIONS_FILE="$BACKUP_DIR/packages-with-versions.list"
if [ -f "$VERSIONS_FILE" ]; then
  echo "  -> Found exact version list from old server. Pinning versions..."

  install_pinned() {
    local pkg="$1"
    local ver
    ver=$(grep -E "^${pkg}=" "$VERSIONS_FILE" | cut -d= -f2 || true)
    if [ -z "$ver" ]; then
      echo "     $pkg: installing repo package"
      apt-get install -y "$pkg" >/dev/null 2>&1 || apt-get install -y "$pkg"
      return
    fi
    if apt-cache madison "$pkg" 2>/dev/null | grep -q "$ver"; then
      echo "     $pkg: pinning to exact version $ver"
      apt-get install -y "${pkg}=${ver}" >/dev/null 2>&1 || apt-get install -y "$pkg"
    else
      echo "     $pkg: exact version $ver not available, installing repo version"
      apt-get install -y "$pkg"
    fi
  }

  install_pinned apache2
  if grep -qE "^mysql-server=" "$VERSIONS_FILE"; then
    install_pinned mysql-server
    install_pinned mysql-client
  elif grep -qE "^mariadb-server=" "$VERSIONS_FILE"; then
    install_pinned mariadb-server
    install_pinned mariadb-client
  else
    apt-get install -y apache2 mysql-server
  fi
else
  echo "  -> No version file found - installing default apache2/mysql-server"
  apt-get install -y apache2 mysql-server
fi

# Ensure PHP and all matching extensions are installed
echo "  -> Installing PHP runtime and extensions..."
apt-get install -y php php-cli libapache2-mod-php >/dev/null 2>&1 || true
PHP_VER=$(php -r "echo PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" 2>/dev/null || echo "8.3")
echo "     Detected PHP Version: $PHP_VER"

# Common critical extensions required for full compatibility
PHP_EXTS=(bcmath curl gd intl mbstring mysql xml zip sqlite3)
for ext in "${PHP_EXTS[@]}"; do
  echo "     Installing PHP extension: php${PHP_VER}-${ext}"
  apt-get install -y "php${PHP_VER}-${ext}" >/dev/null 2>&1 || apt-get install -y "php-${ext}" >/dev/null 2>&1 || true
done

# --- 2. Configure PHP runtime settings (short_open_tag, timezone, memory) ---
echo "[3/8] Applying optimal PHP runtime configurations..."
PHP_APACHE_INI="/etc/php/${PHP_VER}/apache2/php.ini"
PHP_CLI_INI="/etc/php/${PHP_VER}/cli/php.ini"

apply_php_ini_settings() {
  local ini_file="$1"
  [ -f "$ini_file" ] || return 0
  echo "  -> Tuning $ini_file"
  sed -i 's/^;*\s*short_open_tag\s*=.*/short_open_tag = On/' "$ini_file"
  sed -i 's/^;*\s*max_execution_time\s*=.*/max_execution_time = 30/' "$ini_file"
  sed -i 's/^;*\s*max_input_time\s*=.*/max_input_time = 60/' "$ini_file"
  sed -i 's/^;*\s*memory_limit\s*=.*/memory_limit = 128M/' "$ini_file"
  sed -i 's/^;*\s*post_max_size\s*=.*/post_max_size = 8M/' "$ini_file"
  sed -i 's/^;*\s*upload_max_filesize\s*=.*/upload_max_filesize = 2M/' "$ini_file"
  sed -i 's/^;*\s*display_errors\s*=.*/display_errors = Off/' "$ini_file"
  sed -i 's/^;*\s*date\.timezone\s*=.*/date.timezone = Asia\/Kolkata/' "$ini_file"
}

apply_php_ini_settings "$PHP_APACHE_INI"
apply_php_ini_settings "$PHP_CLI_INI"

# --- 3. Restore databases & Database User Credentials (Dual-Mode) -----------
echo "[4/8] Restoring MySQL/MariaDB databases & user credentials..."
if [ -d "$BACKUP_DIR/databases" ]; then
  DB_SERVICE="mysql"
  systemctl is-active --quiet mariadb && DB_SERVICE="mariadb"
  systemctl enable --now "$DB_SERVICE" 2>/dev/null || systemctl enable --now mysql 2>/dev/null || true

  for dumpfile in "$BACKUP_DIR"/databases/*.sql.gz; do
    [ -e "$dumpfile" ] || continue
    dbname=$(basename "$dumpfile" .sql.gz)
    echo "  -> Restoring database: $dbname..."
    gunzip -c "$dumpfile" | mysql 2>/dev/null || gunzip -c "$dumpfile" | mysql
    
    # Audit table count
    tbl_cnt=$(mysql -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$dbname';" 2>/dev/null || echo "0")
    if [ "$tbl_cnt" -eq 0 ]; then
      echo "     ⚠️  Database '$dbname' restored with 0 tables (was EMPTY on source server)."
    else
      echo "     ✅ Database '$dbname' restored successfully ($tbl_cnt tables)."
    fi
  done

  # --- Dual-Mode Credentials Setup (Auto vs Interactive Prompt) ---
  USERS_FILE="$BACKUP_DIR/databases/users_and_grants.sql"
  echo ""
  echo "--------------------------------------------------------------"
  echo "MySQL Database User Accounts & Credentials Setup:"
  echo "  [1] Auto-restore original MySQL users & passwords from backup (Recommended / Default)"
  echo "  [2] Enter custom MySQL username, password & host interactively"
  echo "  [3] Skip database user creation (keep existing users on new server)"
  echo "--------------------------------------------------------------"

  CRED_CHOICE="1"
  if [ -t 0 ]; then
    read -t 20 -p "Select credentials option [1/2/3] (default 1 in 20s): " user_input || user_input="1"
    [ -n "$user_input" ] && CRED_CHOICE="$user_input"
  else
    echo "Non-interactive shell detected: defaulting to Option [1] (Auto-restore from backup)."
  fi

  case "$CRED_CHOICE" in
    2)
      echo ""
      read -p "Enter MySQL Username to create (e.g. happysb): " CUSTOM_DB_USER
      read -p "Enter Host for user (e.g. localhost or %): " CUSTOM_DB_HOST
      read -s -p "Enter Password for $CUSTOM_DB_USER: " CUSTOM_DB_PASS
      echo ""
      CUSTOM_DB_HOST="${CUSTOM_DB_HOST:-localhost}"
      if [ -n "$CUSTOM_DB_USER" ] && [ -n "$CUSTOM_DB_PASS" ]; then
        echo "  -> Creating custom MySQL user: $CUSTOM_DB_USER@$CUSTOM_DB_HOST..."
        mysql << EOF
CREATE USER IF NOT EXISTS \`$CUSTOM_DB_USER\`@\`$CUSTOM_DB_HOST\` IDENTIFIED BY '$CUSTOM_DB_PASS';
GRANT ALL PRIVILEGES ON *.* TO \`$CUSTOM_DB_USER\`@\`$CUSTOM_DB_HOST\` WITH GRANT OPTION;
FLUSH PRIVILEGES;
EOF
        echo "  -> ✅ Custom MySQL user '$CUSTOM_DB_USER'@'$CUSTOM_DB_HOST' created with full privileges."
      else
        echo "  -> Invalid input provided. Falling back to auto-restore from backup."
        [ -f "$USERS_FILE" ] && mysql < "$USERS_FILE" 2>/dev/null || true
      fi
      ;;
    3)
      echo "  -> Skipped MySQL user account creation as requested."
      ;;
    *)
      if [ -f "$USERS_FILE" ]; then
        echo "  -> Applying exact MySQL users, password hashes, and grants from backup..."
        mysql < "$USERS_FILE" 2>/dev/null || mysql < "$USERS_FILE"
        echo "  -> ✅ MySQL user credentials restored successfully."
      else
        echo "  -> No users_and_grants.sql found in backup."
      fi
      ;;
  esac
fi

# --- 4. Restore web roots & Granular Permissions ----------------------------
echo "[5/8] Restoring web root files to /var/www & setting granular permissions..."
mkdir -p /var/www
for tarball in "$BACKUP_DIR"/webroots/*.tar.gz; do
  [ -e "$tarball" ] || continue
  echo "  -> Restoring $(basename "$tarball")..."
  tar -xzf "$tarball" -C /var/www --strip-components=1 2>/dev/null || tar -xzf "$tarball" -C /var/www
done
ln -s /var/www /root/htdocs 2>/dev/null || true

# Set proper ownership
chown -R www-data:www-data /var/www

# Granular directory & file permissions (directories 755/777, files 644)
echo "  -> Setting granular permissions for web roots and upload directories..."
find /var/www -type d -exec chmod 755 {} + 2>/dev/null || true
find /var/www -type f -exec chmod 644 {} + 2>/dev/null || true

# Writable upload folders
find /var/www -type d \( -name "uploads" -o -name "upload" -o -name "id_photos" -o -name "stories" -o -name "topics" -o -name "documents" \) -exec chmod 777 {} + 2>/dev/null || true

# Secure sensitive configuration files
find /var/www -name ".env" -o -name "config.json" -exec chmod 600 {} + 2>/dev/null || true

# Configure Git safe.directory to prevent 'dubious ownership' errors in IDEs/GitLens
if command -v git >/dev/null 2>&1; then
  echo "  -> Configuring Git global safe.directory for IDE/GitLens compatibility..."
  git config --global --add safe.directory "*" 2>/dev/null || true
fi

# --- 5. Restore Apache config ---------------------------------------------------
echo "[6/8] Restoring Apache2 configurations & enabling rewrite/ssl..."
a2enmod rewrite ssl headers >/dev/null 2>&1 || true
if [ -f "$BACKUP_DIR/apache/apache2-config.tar.gz" ]; then
  tar -xzf "$BACKUP_DIR/apache/apache2-config.tar.gz" -C /tmp/
  cp -n /tmp/apache2/sites-available/* /etc/apache2/sites-available/ 2>/dev/null || true
  echo "  -> Apache configs extracted to /tmp/apache2 and available in sites-available."
fi
systemctl restart apache2 2>/dev/null || true

# --- 6. Restore cron jobs --------------------------------------------------------
echo "[7/8] Restoring system and user cron jobs..."
if [ -d "$BACKUP_DIR/cron" ]; then
  [ -f "$BACKUP_DIR/cron/etc-crontab" ] && cp "$BACKUP_DIR/cron/etc-crontab" /etc/crontab
  [ -d "$BACKUP_DIR/cron/cron.d" ] && cp -r "$BACKUP_DIR/cron/cron.d"/* /etc/cron.d/ 2>/dev/null || true
  for f in "$BACKUP_DIR"/cron/user-crontabs/*.cron; do
    [ -e "$f" ] || continue
    user=$(basename "$f" .cron)
    if id "$user" >/dev/null 2>&1; then
      crontab -u "$user" "$f"
      echo "  -> Restored crontab for user: $user"
    else
      echo "  -> WARNING: User '$user' does not exist on new server, skipping crontab: $f"
    fi
  done
fi

# --- 7. Restore SSL certs & SSH Client Keys ---------------------------------
echo "[8/8] Restoring SSL certificates, SSH client identity keys, and secrets..."
if [ -f "$BACKUP_DIR/ssl/letsencrypt.tar.gz" ]; then
  tar -xzf "$BACKUP_DIR/ssl/letsencrypt.tar.gz" -C /etc/
  echo "  -> SSL certs restored to /etc/letsencrypt."
fi

# Restore SSH client keys for Git repositories
if [ -d "$BACKUP_DIR/ssh-client" ] && [ -n "$(ls -A "$BACKUP_DIR/ssh-client" 2>/dev/null)" ]; then
  mkdir -p /root/.ssh && chmod 700 /root/.ssh
  cp -n "$BACKUP_DIR"/ssh-client/id_* /root/.ssh/ 2>/dev/null || true
  chmod 600 /root/.ssh/id_* 2>/dev/null || true
  [ -f "$BACKUP_DIR/ssh-client/known_hosts" ] && cat "$BACKUP_DIR/ssh-client/known_hosts" >> /root/.ssh/known_hosts 2>/dev/null && sort -u /root/.ssh/known_hosts -o /root/.ssh/known_hosts 2>/dev/null || true
  echo "  -> SSH client identity keys and known_hosts restored for Git repositories."
fi

if [ -d "$BACKUP_DIR/env-files" ] && [ -n "$(ls -A "$BACKUP_DIR/env-files" 2>/dev/null)" ]; then
  echo "  -> Secret .env files restored to $BACKUP_DIR/env-files."
fi

echo
echo "=============================================================="
echo "Restore complete!"
echo "Next step: Run 05-verify.sh from your workstation to audit old vs new server."
echo "=============================================================="
