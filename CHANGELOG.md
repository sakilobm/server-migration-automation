# Changelog

All notable changes to the Server Migration Automation toolkit are documented in this file.

## [1.5.0] - 2026-08-18

### Added
- **GitHub SSH Authentication Preservation:** Documented and resolved GitHub push/permission errors by syncing SSH client identity keys (`id_rsa` / `known_hosts`) from source to destination server.
- **Git Global Safe Directory Automation (`04-restore.sh`):** Automatically configures `git config --global --add safe.directory "*"` on destination server to prevent Git "dubious ownership" fatal errors and enable immediate detection of all repositories in IDE extensions like GitLens.
- **Dual-Mode MySQL Credentials Handling (`04-restore.sh`):** Added automated dual-mode user creation. Administrators can choose between auto-restoring original users with exact password hashes from backup (default) or entering custom credentials interactively with prompts.
- **MySQL User Accounts & Password Hashes Export (`02-backup.sh`):** Added `users_and_grants.sql` generation extracting `CREATE USER IF NOT EXISTS ... IDENTIFIED WITH ... AS 'hash'` and full `GRANT` statements for all application users.
- **PHP Extensions Auto-Installation (`04-restore.sh`):** Automated detection and installation of required PHP modules (`bcmath`, `curl`, `gd`, `intl`, `mbstring`, `mysql`, `xml`, `zip`, `sqlite3`).
- **PHP Runtime Configuration Tuning (`04-restore.sh`):** Automated tuning for `short_open_tag = On`, `date.timezone = Asia/Kolkata`, `memory_limit = 128M`, `max_execution_time = 30`, and error reporting across both Apache2 and CLI `php.ini` files.
- **Database Table Statistics & Empty DB Warnings (`01-discover.sh`, `02-backup.sh`, `04-restore.sh`):** Added table count audits per database, explicitly flagging 0-table databases (`highwinnew`, `obm_ecom`, `tenrupeerti_2026`) as `[EMPTY ON SOURCE]` to prevent user confusion.
- **Granular Web Root & Upload Directory Permissions (`04-restore.sh`):** Replaced hardcoded `chmod -R 777` with dynamic `find` rules setting directories to `755`/`777` and regular files to `644` with `www-data:www-data` ownership.
- **Deep Verification Suite (`05-verify.sh`):** Added audits for per-database table counts, MySQL user accounts, PHP active modules, PHP ini directives, upload directory permissions, and direct HTTP `curl --resolve` smoke test.
- **Migration Error Analysis & Prevention Report:** Published comprehensive post-mortem report in `MIGRATION_ERROR_ANALYSIS_AND_PREVENTION_REPORT.md`.

### Fixed
- **MySQL Authentication Denied Error:** Fixed missing non-root MySQL user accounts by automatically restoring user credentials during migration.
- **PHP Shorthand Render Failure:** Resolved blank page issues on templates using `<?` by configuring `short_open_tag = On` during restore.
- **Insecure File Permissions:** Prevented data and configuration files from being marked executable in upload directories.

## [1.4.1] - 2026-08-17

### Fixed
- **`Maanbu-migu-makkal` Uploads Permissions:** Applied full write permissions (`chmod -R 777`) to `/var/www/html/Maanbu-migu-makkal/htdocs/uploads` and subdirectories (`doc_submissions`, `documents`, `feedback_attachments`, `gallery`, `hub`, `id_photos`, `stories`, `topics`) with `www-data:www-data` ownership.
- **Web Root Extraction Path:** Updated `04-restore.sh` to extract web roots directly into `/var/www/html` and created the `/root/htdocs -> /var/www` symlink on the new server.

## [1.4.0] - 2026-08-17

### Fixed
- **`05-verify.sh` Database & PHP Version Comparison:** Enhanced database version checking to auto-detect both `mysql-server` and `mariadb-server`, and updated PHP version detection to query `php -v`.

## [1.3.1] - 2026-08-17

### Fixed
- **`02-backup.sh` & `04-restore.sh` Checksum Self-Verification Bug:** Fixed `CHECKSUMS.sha256` self-verification failure where the manifest file checked its own hash. Updated `02-backup.sh` to exclude `CHECKSUMS.sha256` from `find` and `04-restore.sh` to filter out self-checks.

## [1.3.0] - 2026-08-17

### Fixed
- **`04-restore.sh` Database Stack Auto-Detection:** Replaced hardcoded `mariadb-server` references with auto-detection supporting both `mysql-server` (MySQL 8.0) and `mariadb-server`.
- **`04-restore.sh` Service Name Detection:** Auto-detected active DB service (`mysql` vs `mariadb`) for systemd enabling.

### Added
- **`04-restore.sh` Live Console Progress:** Added step-by-step progress logging (`[1/7]` through `[7/7]`) displaying real-time extraction, checksum validation, package pinning, database imports, and file restorations.

## [1.2.0] - 2026-08-17

### Added
- **`02-backup.sh` Live Console Progress:** Added step-by-step progress logging (`[1/8]` through `[8/8]`) displaying active status for MySQL dumps, web root archiving, cron jobs, SSL certs, and checksum calculations.

## [1.1.0] - 2026-08-17

### Fixed
- **`01-discover.sh` Interactive Hang:** Resolved composer version check hang (`composer -V`) when run as `root` by adding `COMPOSER_ALLOW_SUPERUSER=1`, `--no-interaction`, and redirecting `< /dev/null`.
- **`01-discover.sh` Network Traversal:** Added `-xdev` to `find` command when searching for `.env` files across `/var/www`, `/srv`, and `/home` to avoid scanning external network filesystems (NFS/SSHFS).
- **`01-discover.sh` Cron Globbing:** Added file existence checks (`[ -f "$f" ]`) prior to reading `/etc/cron.d/*` entries.

### Added
- **`01-discover.sh` Live Console Progress:** Added step-by-step progress logging (`[ 1/12]` through `[12/12]`) outputted to standard output so users can monitor execution status in real-time.
