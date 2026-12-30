# Bash Production Toolkit

![CI](https://github.com/fidpa/bash-production-toolkit/actions/workflows/ci.yml/badge.svg)
![ShellCheck](https://img.shields.io/badge/ShellCheck-passing-brightgreen?logo=gnu-bash)
![Release](https://img.shields.io/github/v/release/fidpa/bash-production-toolkit)
![Maintained](https://img.shields.io/badge/Maintained-yes-brightgreen.svg)
![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)
![Bash 4.2+](https://img.shields.io/badge/Bash-4.2%2B-blue?logo=gnu-bash)
![Libraries](https://img.shields.io/badge/Libraries-10-orange)
![Last Commit](https://img.shields.io/github/last-commit/fidpa/bash-production-toolkit)

Ten Bash libraries for the parts of a script that get rewritten in every project: logging,
writing a file without leaving a half-written one behind, alerting a chat channel
without flooding it, retrying a flaky command. You source the files you need. There
is no framework to adopt, no runtime, and no build step.

The count of ten is the file count under [src/](src/): four foundation libraries,
two for monitoring, four utilities. Each has its own version number in its header
and its own document under [docs/](docs/).

## Scope

- **Libraries, not a service.** Nothing here runs on its own; every function is
  called from a script you maintain. The repository has no daemon, no systemd unit,
  and no state of its own beyond the directories the alert libraries write to.
- **`secure-file-utils.sh` is hygiene, not a security boundary.** A write goes to a
  temp file next to the target, gets its permissions set there, and is then renamed
  into place, so a reader sees either the old file or the new one, never a
  half-written or briefly world-readable one, and a full disk leaves the old file
  alone. It does not sandbox the caller. When the target directory is not writable it
  falls back to `sudo mv` from a `0700` temp directory and keeps the owner of an
  existing file with `sudo chown` - the caller decides whether that is acceptable.
  Appends are the exception: when the caller can write the target, `sfu_append_file` appends in
  place, which keeps mode, owner and inode and loses no concurrent lines, but a
  crash mid-write can leave a partial last line.
- **Linux first.** `simple-logging.sh` is written for Linux and macOS, the rest
  assumes Linux; the journal detection of `logging.sh` (it reads `/proc`) and the
  systemd handlers of `error-handling.sh` have no macOS equivalent. `logging.sh`,
  and with it everything that loads it, needs Bash 4.2+; no library runs on the
  Bash 3.2 that ships as `/bin/bash` on macOS.
- **The test suite does not cover everything.** Nine of the ten libraries have unit
  tests, most of them for faults that were fixed, not for every function;
  `simple-logging.sh` has none of its own. See
  [Testing](#testing) for what that does and does not prove.

## Libraries

### Foundation

| Library | What it does |
|---------|--------------|
| [logging.sh](docs/foundation/LOGGING.md) | Six log levels along RFC 5424, all output on stderr; under systemd each line reaches the journal with its own priority. JSON output, opt-in log file; `check_log_rotation` rotates it by size when the script calls it |
| [simple-logging.sh](docs/foundation/LOGGING.md#comparison-loggingsh-vs-simple-loggingsh) | Terminal plus file logging for hooks and short scripts, five levels, no journald |
| [secure-file-utils.sh](docs/foundation/SECURE_FILE_UTILS.md) | `sfu_write_file` and `sfu_heredoc` write through a private temp file, `sfu_append_file` appends in place where it can; `sfu_validate_path` rejects paths outside a given base |
| [error-handling.sh](docs/foundation/ERROR_HANDLING.md) | `set_error_traps` with stack traces, `safe_execute_cmd` and `safe_execute_fn` that run commands without `eval`, plus handlers for network, Docker and systemd failures. The handlers print a diagnosis and also act: they bring an interface up, start an exited container, remove a dead one, and restart or start a service, with `sudo` where needed. Requires `logging.sh` |

### Monitoring

| Library | What it does |
|---------|--------------|
| [alerts.sh](docs/monitoring/ALERTS.md) | Slack-compatible webhooks (Mattermost, Slack, Discord, or any endpoint taking `{"text": "..."}`); one message per alert type per `RATE_LIMIT_SECONDS`, severity derived from the type name |
| [smart-alerts.sh](docs/monitoring/SMART_ALERTS.md) | Holds an event for a grace period before it alerts, and only reports recovery if the outage lasted long enough. State is JSON, so `jq` is required |

### Utilities

| Library | What it does |
|---------|--------------|
| [backup-safety.sh](docs/utilities/BACKUP_SAFETY.md) | Refuses a backup target that is not a mountpoint or sits on the root partition, and checks free space first. Written after a backup wrote 25 GB to an unmounted path |
| [device-detection.sh](docs/utilities/DEVICE_DETECTION.md) | Identifies the host by hostname, IP or config file; `on_device` / `not_on_device` guard host-specific branches, `get_device_architecture` reports arm64 or x86_64 |
| [path-calculator.sh](docs/utilities/PATH_CALCULATOR.md) | Relative paths between files and markdown-aware link paths, for documentation tooling |
| [retry.sh](docs/utilities/RETRY.md) | `retry_with_backoff N command...` with a delay that doubles up to `RETRY_MAX_DELAY` and optional jitter; the doubling is a bounded loop, so a large attempt count cannot overflow |

## Quick Start

```bash
#!/bin/bash
set -uo pipefail

# Source the libraries
source /path/to/bash-production-toolkit/src/foundation/logging.sh
source /path/to/bash-production-toolkit/src/foundation/secure-file-utils.sh

# Use them
log_info "Application started"
sfu_write_file "config data" "/var/lib/myapp/config.txt" "644"
log_notice "Configuration saved"
```

The third argument to `sfu_write_file` is the file mode; without it the file is
written `600`. The libraries set no shell options of their own and do not change
the umask, so `set -uo pipefail` in the example above stays yours: they return exit
codes and leave the reaction to the caller. Log lines go to stderr, so stdout stays
free for what a function returns.

## Installation

Clone the repository and source what you need:

```bash
git clone https://github.com/fidpa/bash-production-toolkit.git
```

```bash
TOOLKIT="/path/to/bash-production-toolkit/src"
source "${TOOLKIT}/foundation/logging.sh"
```

For a copy outside the clone, `install.sh` copies `src/`, `examples/` and `docs/` to
a prefix and writes an `init.sh` that exports `BASH_PRODUCTION_TOOLKIT` and
`BASH_TOOLKIT_LIB`:

```
Usage: ./install.sh [OPTIONS]

Install Bash Production Toolkit to your system.

OPTIONS:
    --prefix DIR         Installation directory (default: ~/.local/share/bash-production-toolkit)
    --skip-completion    Skip bash completion installation
    --help, -h           Show this help message

EXAMPLE:
    ./install.sh
    ./install.sh --prefix /opt/bash-toolkit
    ./install.sh --skip-completion

After installation, add to your .bashrc or .bash_profile:
    export BASH_PRODUCTION_TOOLKIT="~/.local/share/bash-production-toolkit"
    source "${BASH_PRODUCTION_TOOLKIT}/init.sh"
```

The help expands the prefix, so the path in those last lines shows up as your own
home directory. The libraries are under `<prefix>/src/`, with the same subdirectories as
in the clone, so the source line that follows reads
`source "${BASH_TOOLKIT_LIB}/foundation/logging.sh"`. The system-wide installation in the
[Setup Guide](docs/SETUP.md#option-3-system-wide-installation) uses the same script and
layout.

## Configuration

Everything is configured through environment variables set before sourcing.
[config/toolkit.env.example](config/toolkit.env.example) lists all of them with
their defaults; load your copy in the script itself, because its values are not exported.
The table below is the subset that changes behaviour most often.

| Variable | Default | Description |
|----------|---------|-------------|
| `LOG_LEVEL` | `INFO` | Minimum level: `DEBUG`, `INFO`, `NOTICE`, `WARN`, `ERROR`, `CRITICAL` |
| `LOG_FORMAT` | `standard` | `standard`, `json` or `compact` |
| `LOG_TO_STDOUT` | `true` | Console output on stderr; ignored under systemd, where stderr is the journal |
| `LOG_TO_FILE` | `false` | Also write the log file (`LOG_FILE`, default `${LOG_DIR}/script.log`) |
| `LOG_DIR` | `/var/log` | Directory for the log file, used only with `LOG_TO_FILE=true` |
| `LOG_PERFORMANCE` | `false` | Log a metrics line at exit; installs an EXIT trap, so set it before sourcing |
| `LOG_ROTATE_SIZE` | `10M` | Size from which `check_log_rotation` rotates the log file; the script has to call it |
| `LOG_ROTATE_COUNT` | `5` | Rotated files kept |
| `ALERT_WEBHOOK_URL` | none, required | Slack-compatible webhook endpoint for `alerts.sh` |
| `ALERT_WEBHOOK_CACERT` | unset | CA certificate for a self-signed endpoint |
| `ALERTS_PREFIX` | `[System]` | Prefix on every alert message |
| `RATE_LIMIT_SECONDS` | `1800` | Cooldown per alert type |
| `ENABLE_RECOVERY_ALERTS` | `true` | Send a message when a condition clears |
| `STATE_DIR` | `/var/lib/alerts` | Rate-limit state of `alerts.sh`; under systemd the default is the unit's `StateDirectory=` |
| `SMART_ALERT_GRACE_PERIOD` | `180` | Seconds an event must persist before it alerts |
| `SMART_ALERT_RECOVERY_THRESHOLD` | `300` | Minimum outage length for a recovery message |
| `SMART_ALERT_AGGREGATION_WINDOW` | `300` | Reserved; aggregation is not implemented and the value has no effect |
| `SMART_ALERT_QUIET_PERIOD` | `3600` | Events not seen for this long are dropped by `sa_cleanup_old_events` |
| `SMART_ALERT_RETRY_INTERVAL` | `300` | Seconds between two attempts to deliver the same alert |
| `SMART_ALERT_STATE_DIR` | `/var/lib/smart-alerts` | State of `smart-alerts.sh`; under systemd the default is `smart-alerts/` in the unit's `StateDirectory=` |
| `RETRY_BASE_DELAY` | `1` | First delay in seconds, doubled per attempt |
| `RETRY_MAX_DELAY` | `60` | Cap on the delay |
| `RETRY_JITTER` | `0` | Random seconds added on top, `0` turns jitter off |
| `BACKUP_BASE_DIR` | `/opt/backups` | Base directory for `get_backup_path` |
| `BACKUP_MIN_FREE_GB` | `10` | Free space a backup target must have |
| `BACKUP_ALLOW_ROOT` | `false` | `true` accepts a backup target on the root partition |
| `DEVICE_CONFIG_FILE` | `devices.yml` next to the library | YAML device map, read with `yq` if present |
| `DEVICE_OVERRIDE` | unset | Force a device name, for testing |

## Requirements

- Bash 4.2+ (`logging.sh` and everything that loads it)
- Standard Unix utilities (coreutils, plus `df` and `stat` for `backup-safety.sh`)
- `curl` for `alerts.sh`; without it no webhook is sent
- `jq` for `smart-alerts.sh`; the library refuses to load without it
- `yq` for the YAML device map of `device-detection.sh`; hostname and IP detection
  work without it

## Documentation

Full documentation is in the [docs/](docs/) directory:

- [Overview](docs/README.md)
- [Setup Guide](docs/SETUP.md) covers installation, configuration and systemd integration
- [Architecture](docs/ARCHITECTURE.md) covers library dependencies and patterns
- [Troubleshooting](docs/TROUBLESHOOTING.md)

Each library has its own page, linked from the tables above.

## Examples

The [examples/](examples/) directory holds runnable scripts:

```bash
./examples/01-logging-basics.sh
./examples/02-file-operations.sh
./examples/03-webhook-alerts.sh          # needs ALERT_WEBHOOK_URL
./examples/07-self-healing-daemon.sh     # supervise loop: retry + lock + alerts
```

## Testing

The test suite is pure Bash with no `bats`:

```bash
bash tests/run-all.sh
```

`run-all.sh` picks up every `test-*.sh` and `smoke-*.sh` in `tests/`: unit tests per
library, a test of `install.sh` and of the system-wide installation in `docs/SETUP.md`
that writes to a temp directory only, a check of the function names, links and versions in
the documentation, and a smoke test that runs examples 01, 02, 04, 05 and 07 and fails if
one of them exits non-zero or calls a function that does not exist. The unit tests replace `curl`, `docker`, `sudo` and `df` with
functions, so they touch no service and need no privileges; only `jq` has to be
installed. What they do not exercise is the journal, a real webhook, a real `sudo` and a
real mount.

CI (`ci.yml`) runs on every push and pull request against `main`: ShellCheck at
`--severity=warning` over `src`, `examples`, `tests` and `install.sh`, a `bash -n` syntax check over
the same files, and this suite. Pushing a `v*` tag runs the same checks on the tagged
commit, and `release.yml` publishes the release only if they pass.

## Contributing

Contributions welcome. [CONTRIBUTING.md](CONTRIBUTING.md) has the guidelines,
[SECURITY.md](SECURITY.md) the reporting path for anything security relevant.

- **Bug reports**: [open an issue](https://github.com/fidpa/bash-production-toolkit/issues/new?template=bug_report.md)
- **Feature requests**: [request a feature](https://github.com/fidpa/bash-production-toolkit/issues/new?template=feature_request.md)
- **Pull requests**: fork, change, submit

## License

MIT License, see [LICENSE](LICENSE).

## Author

Marc Allgeier ([@fidpa](https://github.com/fidpa))
