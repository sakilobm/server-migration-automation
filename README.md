# Server Migration Toolkit (Ubuntu + Apache2 + MySQL/MariaDB)

Built for: Hostinger VPS → new server, Ubuntu/Debian, Apache2, MySQL/MariaDB, cron jobs.

## Why this approach

A one-time migration doesn't need Ansible/Terraform overhead — five auditable
bash scripts give you the same safety with less setup. Each stage produces a
report so you can **review before proceeding**, instead of trusting a black
box script to move everything correctly.

## Your servers (pre-filled in 00-config.sh)

| | |
|---|---|
| Old server | `root@88.222.241.235` |
| New server | `root@200.234.37.93` |
| SSH key | `~/.ssh/id_ed25519sb` |

**Security note:** rotate this SSH key pair once the migration is done and
verified — good hygiene for any key that's been shared/pasted anywhere,
regardless of how securely.

## Order of operations

```
0. 00-config.sh      (test connectivity first) → chmod +x 00-config.sh && ./00-config.sh
   → Confirms SSH works to both servers with your key before you do anything else.

1. 01-discover.sh   (on OLD server)  → generates full inventory report
   → READ the report. This is your source of truth for what exists.

2. 02-backup.sh      (on OLD server) → packages DBs, web roots, apache
   config, cron jobs, SSL certs, .env files into one checksummed bundle

3. 03-transfer.sh    (on OLD server) → rsyncs the bundle to the new server,
   verifies checksums match before declaring success
   Usage: ./03-transfer.sh <bundle.tar.gz>
   (defaults to new server 200.234.37.93 with your key automatically)

4. 04-restore.sh     (on NEW server) → extracts bundle, verifies checksums,
   installs Apache2/MariaDB pinned to old server's exact versions,
   restores DBs/web roots/cron/SSL
   Usage: ./04-restore.sh /root/migration-backup-XXXXXX.tar.gz

5. 05-verify.sh      (from your laptop) → SSHes into both servers and diffs
   DB counts, file counts, cron counts, service status, exact versions
   Usage: ./05-verify.sh
   (defaults to both your servers with your key automatically)
```

Note: `00-config.sh` only needs to exist alongside `03-transfer.sh` and
`05-verify.sh` — copy all 7 files to the same folder wherever you run them
from (old server, new server, and your laptop each need a copy).

## Before you run anything

1. **Test on a staging/snapshot VPS first if possible.** Hostinger lets you
   take a VPS snapshot — snapshot the new server before restore, so you can
   roll back and re-run cleanly if something's off.
2. **SSH key auth** should be set up between your machine and both servers
   (script 03 and 05 need password-less SSH, or add `-o` options for keys).
3. Review `env-files-found.txt` from discovery — these hold DB passwords and
   API keys. They're backed up, but double check permissions after restore
   (script already chmod 600s them, but re-verify).

## What is Automated in v1.5.0

- **Dual-Mode DB Credentials** — `04-restore.sh` allows you to auto-restore original MySQL users and password hashes directly from the backup (Option 1 - default), or interactively enter a custom username/password/host (Option 2), or skip user creation (Option 3).
- **PHP Extensions & ini Tuning** — Automatically detects and installs all active PHP extensions (`bcmath`, `curl`, `gd`, `intl`, `mbstring`, `mysql`, `xml`, `zip`, `sqlite3`), and configures critical runtime directives (`short_open_tag = On`, `date.timezone = Asia/Kolkata`, `memory_limit = 128M`).
- **Granular Permissions** — Automatically sets directory permissions (`755`/`777`) and file permissions (`644`) dynamically for web roots and upload directories with `www-data:www-data` ownership.
- **Empty Database Notifications** — 0-table databases are flagged as `⚠️ [EMPTY ON SOURCE]` in backup, restore, and verify reports to avoid confusion.
- **Full Verification Suite** — `05-verify.sh` compares table counts per database, MySQL users, PHP modules, and executes live HTTP `curl --resolve` smoke tests.

## What requires manual attention

- **Apache config review** — Virtual host configs are extracted to `/tmp/apache2` and sites-available for review before production cutover.
- **Browser Cache** — Always verify the migrated site using **Incognito Mode** (`Ctrl + Shift + N`) or perform a hard refresh (`Ctrl + Shift + R`) to avoid viewing stale cached responses.
- **DNS cutover** — Switch DNS records (A record) to point to the new server IP (`200.234.37.93`) once `05-verify.sh` confirms parity.

## Suggested timeline for the actual cutover

1. Lower your domain's DNS TTL to 300s, a day or two beforehand.
2. Run discover → backup → transfer → restore (site is still live on old
   server the whole time — zero downtime so far).
3. Smoke test the new server directly (by IP or `/etc/hosts` override).
4. Run verify — confirm no unexplained mismatches.
5. Switch DNS to new server IP.
6. Keep the old server running untouched for 3-7 days as a rollback option.
7. Decommission old server only after confirming new one is stable.

## Making backup/restore repeatable (optional next step)

If you expect to migrate again in future (e.g. periodic server upgrades),
it's worth converting this into a scheduled backup routine too — same
`02-backup.sh` logic run nightly via cron, pushed to off-site storage. Ask
if you'd like that variant.
