# Server Migration Post-Mortem & Error Prevention Report
**Migration Session:** 2026-08-18  
**Source Server (OLD):** `root@88.222.241.235` (Honlor - Ubuntu 24.04, Apache 2.4, MySQL 8.0, PHP 8.3)  
**Destination Server (NEW):** `root@200.234.37.93` (sbk - Ubuntu 24.04, Apache 2.4, MySQL 8.0, PHP 8.3)  
**Primary Project:** `Maanbu-migu-makkal` (`https://maanbumigumakkal.com`)

---

## 📋 Executive Summary

During the server migration, 6 core technical issues were identified and resolved. While database data and web root files were transferred safely, discrepancies in MySQL user authentication, PHP runtime configuration (`short_open_tag`, extensions), and file permissions caused application errors and empty frontend views.

All issues have been resolved on the live new server, and the automation scripts in `/root/server-migration-automation/` have been permanently upgraded with dual-mode credential handling, automated runtime configuration, and deep-verification checks.

---

## 🔍 Detailed Error Analysis & Resolutions

### 1. MySQL User Authentication & Password Discrepancy
- **Symptoms:**
  Application failed to connect to MySQL database with error:
  `ERROR 1045 (28000): Access denied for user 'happysb'@'localhost' (using password: NO / YES)`
- **Root Cause:**
  The original `02-backup.sh` only ran `SHOW GRANTS FOR ...`, which omits user password hashes and authentication plugins (`caching_sha2_password` vs `mysql_native_password`). Furthermore, `04-restore.sh` did not recreate non-root application users, leaving the destination server with only `root` and default system accounts.
- **Manual Fix Applied:**
  Executed SQL on the new server to recreate `happysb@localhost` and `happysb@%` with password `SBk@55376` and granted all permissions on `maanbu-migu`, `obmstudio`, `obm_picplaza`, `rti_tracker`.
- **Script Automation & Prevention:**
  - `02-backup.sh` now extracts complete `CREATE USER ... IDENTIFIED WITH ... AS 'hash'` and `GRANT` statements into `users_and_grants.sql`.
  - `04-restore.sh` includes **Dual-Mode Credential Handling**:
    1. **Automatic Mode (Default):** Restores exact user accounts and password hashes from the source backup.
    2. **Interactive/Custom Mode:** Prompts the administrator to input custom username, host, and password if rotation is desired.

---

### 2. Confusion Over Empty Databases (`highwinnew`, `obm_ecom`, `tenrupeerti_2026`)
- **Symptoms:**
  Databases `highwinnew`, `obm_ecom`, and `tenrupeerti_2026` appeared with 0 tables in Adminer/MySQL on the new server, raising suspicion of data loss during migration.
- **Root Cause:**
  These 3 databases had 0 tables on the source server at the time of backup (backup file size was ~640 bytes). The migration scripts did not provide table-count visibility during backup or restore.
- **Manual Fix Applied:**
  Audited the source database schema and verified table counts directly on `88.222.241.235`, confirming 0 tables existed originally.
- **Script Automation & Prevention:**
  - `01-discover.sh` and `02-backup.sh` now log table counts and row counts for each database into `database-summary.txt`.
  - Any database with 0 tables is explicitly flagged in console logs as `⚠️ [EMPTY ON SOURCE - 0 TABLES]` during both backup and restore so administrators are not misled.

---

### 3. PHP Shorthand (`<?`) & Critical `php.ini` Directives
- **Symptoms:**
  PHP application files using PHP shorthand opening tags (`<?` instead of `<?php`) or relying on specific timezone / memory limits failed or rendered blank pages.
- **Root Cause:**
  `04-restore.sh` installed standard Apache and MySQL packages but did not apply custom PHP configuration. On fresh Ubuntu 24.04 installs, PHP 8.3 defaults to `short_open_tag = Off`, `date.timezone = UTC`, and `memory_limit = -1` (CLI) or default values.
- **Manual Fix Applied:**
  Updated `/etc/php/8.3/apache2/php.ini` and `/etc/php/8.3/cli/php.ini` with:
  ```ini
  short_open_tag = On
  date.timezone = Asia/Kolkata
  memory_limit = 128M
  max_execution_time = 30
  max_input_time = 60
  post_max_size = 8M
  upload_max_filesize = 2M
  display_errors = Off
  ```
  Followed by `systemctl restart apache2`.
- **Script Automation & Prevention:**
  - `02-backup.sh` captures source PHP ini settings and active modules into `$BACKUP_ROOT/php/`.
  - `04-restore.sh` automatically configures `short_open_tag = On`, matching timezone, and memory limits across both Apache and CLI `php.ini` files.

---

### 4. Missing PHP Extensions
- **Symptoms:**
  Potential runtime fatal errors due to missing PHP extension functions (e.g. `curl_init`, `imagecreatefromjpeg`, `mb_substr`, `zip_open`).
- **Root Cause:**
  `04-restore.sh` only installed `apache2` and `mysql-server`, relying on minimal base PHP without matching extensions installed on the source VPS.
- **Manual Fix Applied:**
  Installed all missing extensions via:
  `apt-get install -y php8.3-bcmath php8.3-curl php8.3-gd php8.3-intl php8.3-mbstring php8.3-xml php8.3-zip php8.3-sqlite3`
- **Script Automation & Prevention:**
  - `01-discover.sh` and `02-backup.sh` capture the complete list of active PHP modules and installed PHP deb packages.
  - `04-restore.sh` parses this list and automatically runs `apt-get install -y` for all required `php${PHP_VER}-<module>` packages.

---

### 5. Uploads Folder & File Permission Anomalies
- **Symptoms:**
  Upload directories or JSON configuration files inside upload directories risked permission errors or becoming dangerous executables if `chmod -R 777` was applied.
- **Root Cause:**
  A single hardcoded `chmod -R 777 /var/www/html/.../uploads` made all files (`.json`, `.jpg`, `.pdf`) executable (`rwxrwxrwx`), which is insecure and breaks standard web server execution rules.
- **Manual Fix Applied:**
  Applied granular permissions:
  - Writable upload directories (`id_photos`, `stories`, `topics`, `documents`): `777` or `755` owned by `www-data:www-data`.
  - JSON settings and data files (`volunteer_settings.json`, etc.): `644` owned by `www-data:www-data`.
- **Script Automation & Prevention:**
  - `04-restore.sh` dynamically locates all `uploads/` directories across `/var/www/` and uses `find` to set directories to `777`/`755` and files to `644` with `www-data:www-data` ownership.

---

### 6. Browser Cache False Alarms (Blank Page on Live Site)
- **Symptoms:**
  Frontend page at `https://maanbumigumakkal.com/` showed an empty/stale layout even though server data and PHP execution were 100% functional.
- **Root Cause:**
  Browser cached earlier empty responses or DNS routing artifacts from before DB records were verified. Direct curl inspection confirmed the server was returning 71KB of valid HTML.
- **Manual Fix Applied:**
  Hard refresh (`Ctrl + Shift + R`) or Incognito window resolved the view immediately.
- **Script Automation & Prevention:**
  - `05-verify.sh` now performs automated direct HTTP `curl --resolve` requests to verify HTTP status `200` and payload delivery, and prints clear instructions to test in Incognito mode.

---

### 7. GitHub Push Permission & GitLens Missing Repositories
- **Symptoms:**
  - GitLens and VS Code initially showed no git repositories.
  - Attempting to push changes to GitHub produced:  
    `"You don't have permissions to push to 'sakilobm/Maanbu-Migu-Makkal' on GitHub. Would you like to create a fork and push to it instead?"`
- **Root Cause:**
  1. Git repositories in `/var/www/html/` had `www-data` ownership, causing Git to reject operations with `fatal: detected dubious ownership` until `safe.directory` was configured.
  2. The GitHub deployment SSH key (`id_rsa` / `id_rsa.pub`) present on the old server was not copied to the new server's `/root/.ssh/`, causing GitHub SSH authentication to fail with `Permission denied (publickey)`.
- **Manual Fix Applied:**
  1. Configured `git config --global --add safe.directory "*"`, user name, and email.
  2. Copied authorized `id_rsa` and `known_hosts` to the new server (`200.234.37.93`). Verified with `ssh -T git@github.com` which confirmed: `Hi sakilobm! You've successfully authenticated`.
- **Script Automation & Prevention:**
  - `04-restore.sh` automatically configures `git config --global --add safe.directory "*"` upon restore.
  - Added SSH key check and verification in migration checklist.

---

## 🛠️ Summary of Automation Script Upgrades (v1.5.0)

| Script | New Features & Fixes |
|---|---|
| **`01-discover.sh`** | Added PHP extensions discovery, `php.ini` directives inventory, MySQL user list, and database table/row count breakdown. |
| **`02-backup.sh`** | Added `users_and_grants.sql` export with password hashes, `database-summary.txt` with empty DB warnings, and `/etc/php` configuration packaging. |
| **`03-transfer.sh`** | Enhanced SHA256 checksum verification with progress indicators. |
| **`04-restore.sh`** | Added **Dual-Mode DB credentials** (auto-restore or interactive prompt), auto-installation of all PHP modules, automated `php.ini` tuning (`short_open_tag`, timezone, memory), granular upload permissions (`find` dirs `777`, files `644`), and empty DB console notices. |
| **`05-verify.sh`** | Added table count parity checks per database, MySQL user account audit, PHP modules diff, PHP ini settings verification, upload permissions check, and direct HTTP curl smoke test. |

---

## 📌 Standard Operating Procedure (SOP) for Future Migrations

1. **Step 0:** Run `00-config.sh` to confirm SSH connectivity with key to both servers.
2. **Step 1:** Run `01-discover.sh` on OLD server and review report.
3. **Step 2:** Run `02-backup.sh` on OLD server. Check output for any `⚠️ [EMPTY ON SOURCE]` database warnings.
4. **Step 3:** Run `03-transfer.sh <bundle.tar.gz>` on OLD server to push bundle to NEW server.
5. **Step 4:** Run `04-restore.sh <bundle.tar.gz>` on NEW server. Select whether to restore source DB credentials automatically or input custom credentials when prompted.
6. **Step 5:** Run `05-verify.sh` from management workstation to confirm 100% parity before DNS cutover.
7. **Step 6:** Smoke test site using `curl --resolve` or temporary `/etc/hosts` override in an **Incognito Browser Window**.
8. **Step 7:** Update DNS records to point to the NEW server IP.
