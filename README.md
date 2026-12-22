# useful-shell-scripts

100 production-grade shell scripts for system administration, auditing, and operational tasks. Each script is self-contained, follows consistent conventions, and is written to be readable by learners while being robust enough for production use.

## Repository Structure

```
scripts/
├── backup/           # 5 scripts  — backup, prune, verify, rsync mirror, restore
├── containers/       # 5 scripts  — Docker disk usage, health, logs, policy, prune
├── database/         # 5 scripts  — PostgreSQL/MySQL/SQLite backup & health checks
├── deploy/           # 5 scripts  — atomic symlink releases, locks, health gates, rollback, verify
├── disk/             # 5 scripts  — usage, inodes, SMART, open deleted files, top directories
├── dns/              # 5 scripts  — propagation, DNSSEC, mail records, AXFR audit, resolve
├── files/            # 5 scripts  — broken symlinks, large files, orphans, recent changes, stale cleanup
├── firewall/         # 5 scripts  — ufw/iptables/nftables/firewalld audits, backend report
├── kubernetes/       # 5 scripts  — cert audit, crashloops, node health, pending pods, workload audit
├── logs/             # 5 scripts  — logrotate check, compression, copytruncate, growth, journal vacuum
├── monitoring/       # 5 scripts  — HTTP/TCP checks, load, memory, Prometheus targets
├── network/          # 5 scripts  — curl timing, bandwidth, errors, listening ports, MTU probe
├── process/          # 5 scripts  — top memory, zombies, process tree, FD usage, stop listener
├── scheduling/       # 5 scripts  — cron audit/report, cron lock runner, at jobs, systemd timers
├── ssh/              # 5 scripts  — sshd config audit, authorized_keys, host keys, known_hosts, login failures
├── system/           # 5 scripts  — uptime/reboot, time sync, sysctl audit, mount options, OS patches
├── systemd/          # 5 scripts  — failed units, timer report, service audit, restart failed, boot report
├── tls/              # 5 scripts  — cert expiry, endpoint verify, protocol audit, SAN report, key match
├── users/            # 5 scripts  — local users, sudoers, privileged groups, password expiry, login.defs
└── web/              # 5 scripts  — nginx config test, HTTP headers, redirects, cache, webroot permissions
```

Total: **20 categories × 5 scripts = 100 scripts**

## Conventions

Every script follows these conventions:

- **Shebang & safety**: `#!/usr/bin/env bash` with `set -Eeuo pipefail`, `IFS=$'\n\t'`, `export LC_ALL=C`
- **Self-documenting**: Usage, purpose, and exit codes in a header comment block; `awk`-parsed by `--help`
- **Dry-run by default**: Mutating operations require an explicit `--apply` flag
- **Explicit dependencies**: Checks for required commands (`awk`, `curl`, `jq`, `sshd`, etc.) and readable files
- **Structured output**: Human-readable summary plus machine-parseable fields; final line always states overall status
- **Exit codes**: Consistent semantics per category
  - Monitoring/audit: `0 OK`, `1 WARNING`, `2 CRITICAL`, `3 UNKNOWN/usage`
  - Report scripts: `0 success`, `1 threshold reached`, `2 error`, `3 usage`
  - Mutation scripts: `0 applied`, `1 nothing to do`, `2 error`, `3 usage`

## Quick Start

```bash
# Make sure scripts are executable (they already are in the repo)
chmod +x scripts/**/*.sh

# Show usage for any script
scripts/ssh/sshd-config-audit.sh --help

# Run a read-only audit
scripts/ssh/sshd-config-audit.sh

# Run with a custom config file
scripts/ssh/sshd-config-audit.sh --file /etc/ssh/sshd_config

# Run a monitoring check with custom thresholds
scripts/monitoring/check-load-average.sh --warn 2.0 --crit 4.0
```

## Safety Model

- **No destructive defaults**: Every script that modifies state requires `--apply` or equivalent
- **Input validation**: All options validated; unknown options produce `UNKNOWN` (exit 3)
- **Privilege awareness**: Scripts that need root document it; most run read-only as non-root
- **Temporary files**: Created under `$TMPDIR` with `mktemp -d`, cleaned up on `EXIT` trap
- **No external dependencies**: Only standard CLI tools (`awk`, `sed`, `grep`, `curl`, `jq`, `openssl`, `sshd`, `systemctl`, etc.)

## Learner Guidance

These scripts demonstrate production shell patterns:

| Pattern | Example Script |
|---------|----------------|
| `awk`-based header parser for `--help` | Any script |
| `getopts`-style long-option parsing | `scripts/backup/backup-directory.sh` |
| Safe temporary directories with `trap` | `scripts/ssh/sshd-config-audit.sh` |
| Associative arrays for config maps | `scripts/ssh/sshd-config-audit.sh` |
| `read` with custom `IFS` for space-splitting | `scripts/system/uptime-reboot-check.sh` |
| Subshell `set +e` for command capture | `scripts/web/http-header-audit.sh` |
| Worst-severity tracking without `set -e` abort | `scripts/monitoring/check-load-average.sh` |
| Fixture-based testing with PATH shims | `scripts/firewall/*.sh` |

## Categories in Detail

### backup/
| Script | Purpose |
|--------|---------|
| `backup-directory.sh` | Rsync a directory to a timestamped archive with rotation |
| `prune-backups.sh` | Prune old backups by count/age/size |
| `verify-backups.sh` | Verify backup integrity via manifest checksums |
| `rsync-mirror.sh` | Maintain a rsync mirror with `--delete` (requires `--apply`) |
| `restore-archive.sh` | Restore from a timestamped backup archive |

### containers/
| Script | Purpose |
|--------|---------|
| `docker-disk-usage.sh` | Report Docker disk usage (images, containers, volumes, build cache) |
| `docker-health-audit.sh` | Check container health statuses and restart counts |
| `docker-log-size.sh` | Report container log sizes and warn on large logs |
| `docker-policy-audit.sh` | Audit container security (privileged, host network, capabilities) |
| `docker-prune.sh` | Prune unused Docker objects (requires `--apply`) |

### database/
| Script | Purpose |
|--------|---------|
| `backup-postgres.sh` | `pg_dump` with compression, rotation, and optional S3 upload |
| `backup-mysql.sh` | `mysqldump` with compression and rotation |
| `backup-sqlite.sh` | Online SQLite backup via `.backup` command |
| `check-postgres.sh` | Connection, replication lag, long-running queries, bloat |
| `check-redis.sh` | Memory, connected clients, keyspace, replication |

### deploy/
| Script | Purpose |
|--------|---------|
| `atomic-symlink-release.sh` | Atomic deploy via symlink swap with rollback |
| `deploy-lock.sh` | Cooperative lock for deployment serialization |
| `http-health-gate.sh` | Wait for HTTP endpoint to pass health checks |
| `rollback-symlink-release.sh` | Rollback to previous symlink target |
| `verify-artifact.sh` | Verify artifact checksums and signatures |

### disk/
| Script | Purpose |
|--------|---------|
| `disk-usage-check.sh` | Warn/crit on filesystem usage thresholds |
| `inode-usage-check.sh` | Warn/crit on inode exhaustion |
| `smart-health-check.sh` | Parse `smartctl` for disk health |
| `deleted-open-files.sh` | Find deleted-but-open files holding disk space |
| `top-dirs.sh` | Largest directories under a path |

### dns/
| Script | Purpose |
|--------|---------|
| `dns-propagation-check.sh` | Check A/AAAA/CNAME across multiple resolvers |
| `dns-dnssec-check.sh` | Validate DNSSEC chain for a zone |
| `dns-mail-records-check.sh` | SPF, DKIM, DMARC, MTA-STS, TLS-RPT |
| `dns-axfr-audit.sh` | Attempt zone transfer (authorized only) |
| `resolve-check.sh` | Basic resolution latency and correctness |

### files/
| Script | Purpose |
|--------|---------|
| `broken-symlink-cleanup.sh` | Find and optionally remove broken symlinks |
| `large-files-report.sh` | Report files larger than threshold |
| `orphan-file-audit.sh` | Find files not owned by any package/user |
| `recent-file-changes.sh` | Files modified within a time window |
| `stale-file-cleanup.sh` | Remove files older than N days (requires `--apply`) |

### firewall/
| Script | Purpose |
|--------|---------|
| `ufw-status-check.sh` | Parse `ufw status numbered` for rules/policies |
| `iptables-policy-audit.sh` | Audit `iptables` filter table policies |
| `nftables-policy-audit.sh` | Audit `nft` ruleset for default-deny |
| `firewalld-service-audit.sh` | Check firewalld zones/services/ports |
| `firewall-backend-report.sh` | Detect active backend and summarize rules |

### kubernetes/
| Script | Purpose |
|--------|---------|
| `k8s-cert-audit.sh` | Check certificate expiry in kubeconfig/secrets |
| `k8s-crashloop-report.sh` | Pods in CrashLoopBackOff with restart counts |
| `k8s-node-health.sh` | Node Ready status, conditions, resource pressure |
| `k8s-pending-pods.sh` | Pods stuck in Pending with scheduling reasons |
| `k8s-workload-audit.sh` | Workload resource limits, probes, securityContext |

### logs/
| Script | Purpose |
|--------|---------|
| `check-logrotate-config.sh` | Validate `/etc/logrotate.d/*` configs |
| `compress-old-logs.sh` | Compress rotated logs older than N days |
| `copytruncate-log.sh` | Safe copy-truncate for active log files |
| `log-growth-report.sh` | Report log growth rate over time |
| `vacuum-systemd-journal.sh` | `journalctl --vacuum-time/size` (requires `--apply`) |

### monitoring/
| Script | Purpose |
|--------|---------|
| `check-http-endpoint.sh` | HTTP status, latency, body match, cert expiry |
| `check-tcp-port.sh` | TCP connect latency with optional TLS handshake |
| `check-load-average.sh` | 1/5/15-min load vs CPU count thresholds |
| `check-memory.sh` | Memory/swap usage vs thresholds |
| `prometheus-target-audit.sh` | Scrape target health from Prometheus API |

### network/
| Script | Purpose |
|--------|---------|
| `curl-timing.sh` | Detailed curl timing breakdown (DNS, connect, TLS, TTFB) |
| `interface-bandwidth-report.sh` | `ss`/`ip` based RX/TX rates per interface |
| `interface-errors-check.sh` | Interface error/drop/collision counters |
| `listening-ports-report.sh` | `ss -ltnp` parsed into a table |
| `mtu-probe.sh` | Path MTU discovery via ping with DF bit |

### process/
| Script | Purpose |
|--------|---------|
| `top-memory-processes.sh` | Top N processes by RSS with command lines |
| `zombie-process-check.sh` | Count and list zombie processes |
| `process-tree.sh` | ASCII tree from `ps` for a PID or user |
| `process-fd-usage.sh` | File descriptor count per process |
| `stop-listener.sh` | Graceful SIGTERM then SIGKILL for a listening port |

### scheduling/
| Script | Purpose |
|--------|---------|
| `cron-file-audit.sh` | Audit `/etc/cron*`, `/var/spool/cron` for suspicious entries |
| `cron-job-report.sh` | Parse and report all scheduled cron jobs |
| `cron-lock-runner.sh` | Run a command with a flock lock (timeout, logging) |
| `at-job-report.sh` | List pending `at` jobs |
| `systemd-timer-analyze.sh` | Analyze systemd timers (next/last/overdue) |

### ssh/
| Script | Purpose |
|--------|---------|
| `sshd-config-audit.sh` | Effective config audit via `sshd -T` (temp host key) |
| `authorized-keys-audit.sh` | Check `~/.ssh/authorized_keys` for options, duplicates, key types |
| `ssh-host-key-report.sh` | Inventory host keys: type, size, fingerprint, permissions |
| `ssh-known-host-check.sh` | Verify known_hosts entries against live host keys |
| `ssh-login-failures.sh` | Parse auth log for failed logins by user/IP/method |

### system/
| Script | Purpose |
|--------|---------|
| `uptime-reboot-check.sh` | Uptime, boot time, reboot markers, min/max thresholds |
| `time-sync-check.sh` | Clock offset via `chronyc`/`timedatectl` with warn/crit ms |
| `sysctl-audit.sh` | Kernel sysctl security baseline (live or snapshot file) |
| `mount-option-audit.sh` | Verify `nosuid,nodev,noexec` on tmpfs and network mounts |
| `os-patch-report.sh` | Pending updates via apt/dnf/yum/zypper/pacman/apk |

### systemd/
| Script | Purpose |
|--------|---------|
| `systemd-failed-units.sh` | List failed units with failure reasons |
| `systemd-timer-report.sh` | All timers with next/last run (parses `@epoch`) |
| `systemd-service-audit.sh` | Service security: `DynamicUser`, `ProtectSystem`, etc. |
| `systemd-restart-failed.sh` | Restart failed units (requires `--apply`) |
| `systemd-boot-report.sh` | Boot time, firmware, kernel command line |

### tls/
| Script | Purpose |
|--------|---------|
| `check-cert-expiry.sh` | Cert expiry days remaining (warn/crit thresholds) |
| `tls-verify-endpoint.sh` | Full chain verification, hostname, OCSP stapling |
| `tls-protocol-audit.sh` | Test TLS 1.0–1.3 and cipher suites via `openssl s_client` |
| `cert-san-report.sh` | List Subject Alternative Names from cert |
| `cert-key-match.sh` | Verify private key matches certificate |

### users/
| Script | Purpose |
|--------|---------|
| `local-user-audit.sh` | Local accounts: UID 0, no password, shell access |
| `sudoers-audit.sh` | `visudo -c` plus NOPASSWD, wildcard, risky commands |
| `privileged-group-audit.sh` | Members of wheel/sudo/docker/lxd/etc. |
| `password-expiry-report.sh` | `chage -l` for expiring/expired passwords |
| `login-defs-audit.sh` | `/etc/login.defs` baseline (PASS_MAX_DAYS, etc.) |

### web/
| Script | Purpose |
|--------|---------|
| `nginx-config-test.sh` | `nginx -t` with optional `-c` config file |
| `http-header-audit.sh` | Security headers: HSTS, CSP, X-Frame-Options, cookies, etc. |
| `http-redirect-audit.sh` | Redirect chain: loops, downgrades, max-hops, schemes |
| `http-cache-audit.sh` | Cache-Control, Expires, ETag, validators, cookies |
| `webroot-permission-audit.sh` | World-writable, executables, exposed secrets/VCS in web root |

## Contributing

1. Follow the existing conventions (safety, headers, exit codes, `IFS`)
2. Add a script to the appropriate category directory (or propose a new one)
3. Include `--help` output via the header comment format
4. Test with `bash -n` and at least one fixture-based test
5. Keep scripts self-contained (no shared library dependencies)

## License

MIT — see `LICENSE` if present, otherwise standard MIT terms apply.