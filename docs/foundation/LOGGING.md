# Logging Libraries

This document covers two logging libraries:
- **logging.sh** (v3.1.0) - Full-featured structured logging (6-level, RFC 5424 aligned)
- **simple-logging.sh** (v1.2.2) - Lightweight logging for simple scripts

## Quick Decision Guide

| Use Case | Library |
|----------|---------|
| systemd services / daemons | logging.sh |
| Production monitoring scripts | logging.sh |
| JSON log aggregation | logging.sh |
| Git hooks | simple-logging.sh |
| Cross-platform scripts (Linux + macOS) | simple-logging.sh |
| Quick utility scripts | simple-logging.sh |

---

# logging.sh (v3.1.0)

Full-featured structured logging with journal-aware output (correct priorities when run as a
systemd service), JSON output, opt-in file logging with rotation, and performance metrics.
6 log levels aligned with RFC 5424 syslog priorities (DEBUG through CRITICAL).

All console output goes to **stderr**; stdout stays free for return values.
Upgrading from v2.x? See [Migrating from v2.x](#migrating-from-v2x).

## Quick Start

```bash
#!/bin/bash
set -uo pipefail

# Configuration goes BEFORE source (LOG_LEVEL is read once, at source time)
export LOG_LEVEL="INFO"

source /path/to/foundation/logging.sh

log_info "Application started"
log_notice "Service ready and accepting connections"  # Significant positive event
log_warning "Configuration not found, using defaults"
log_error "Failed to connect to database"
log_critical "Data corruption detected, halting"
```

In a terminal this prints `[HH:MM:SS] [LEVEL] message` lines on stderr. Started by systemd, the
same script writes straight into the journal with the matching priority - no configuration needed.

## Installation

```bash
source /path/to/bash-production-toolkit/src/foundation/logging.sh
```

Requires Bash 4.2+ (`printf '%(...)T'`).

## Output Channels

Every `log_*` function (including `log_json`, the `*_structured` variants and
`LOG_FORMAT=compact`) writes through the same channel rules:

| Situation | Console (stderr) | Log file |
|-----------|------------------|----------|
| Under systemd (stderr is the journal) | `<N>[LEVEL] message`, one journal entry per line, priority `<N>` per level, no own timestamp. `LOG_TO_STDOUT` is ignored | Only with `LOG_TO_FILE=true` |
| Terminal or pipe, `LOG_TO_STDOUT=true` (default) | `[HH:MM:SS] [LEVEL] message` | Only with `LOG_TO_FILE=true` |
| Terminal or pipe, `LOG_TO_STDOUT=false` | nothing | Always (otherwise the run would be silent) |

- **stdout is never used for log output.** `result=$(my_function)` captures only what the
  function echoes, and `my-script --json | jq` gets clean JSON, even when the function logs.
- **Journal detection:** systemd exports `JOURNAL_STREAM=<device>:<inode>` for the stream it
  connects to the service. The library compares it with fd 2 (coreutils `stat` on
  `/proc/<pid>/fd/2`) on the first log call. Only a match counts: CI jobs and desktop terminals
  that merely inherit the variable stay in terminal mode, and so does every system without
  `/proc` (e.g. macOS).
- **Priorities:** in the journal, `journalctl -p warning` shows WARNING, ERROR and CRITICAL;
  `journalctl -p err` shows ERROR and CRITICAL (see [Log Levels](#log-levels-rfc-5424-aligned)).
- **Journal identifier:** entries carry the name of the process the unit starts, or the unit's
  `SyslogIdentifier=` - not `SCRIPT_NAME`. Query by unit (`journalctl -u my-service`), or set
  `SyslogIdentifier=my-service` in the unit to make `journalctl -t my-service` work.
- **File format:** `[YYYY-MM-DD HH:MM:SS] [LEVEL] message` in `LOG_FILE`
  (default `${LOG_DIR}/script.log`). A multi-line message has this prefix on every line, so
  text after a line break cannot pass for an entry of its own. JSON lines go to `LOG_FILE`,
  default `${LOG_DIR}/script.json`. A missing directory is created.
- **Unwritable file:** a warning on stderr names the file once, and the script goes on. Lines
  that are not on the console (`LOG_TO_STDOUT=false`) go to stderr instead. `sudo` is never
  used. For a file in `/var/log` that a normal user writes, create it once and change its owner.

Console formats per `LOG_FORMAT` (terminal mode):

| `LOG_FORMAT` | Line |
|--------------|------|
| `standard` (default) | `[14:03:12] [WARNING] Disk usage high MOUNT=/var` |
| `compact` | `[14:03:12] WARNING: Disk usage high MOUNT=/var` |
| `json` | `{"timestamp":"...","level":"WARNING","message":"Disk usage high",...,"MOUNT":"/var"}` |

Under systemd, `standard` and `compact` both become `<4>[WARNING] Disk usage high MOUNT=/var`,
and `json` becomes `<4>{...}` (one entry per JSON object).

## API Reference

### Primary Functions

#### log_info
```bash
log_info "message" [context...]
```
Log an INFO level message with optional KEY=VALUE context.

**Parameters:**
- `message` - The log message
- `context...` - Optional KEY=VALUE pairs, appended to the message text

**Example:**
```bash
log_info "User logged in" "USER=alice" "IP=192.168.1.100"
# [12:00:00] [INFO] User logged in USER=alice IP=192.168.1.100
```

#### log_warning
```bash
log_warning "message" [context...]
```
Log a WARNING level message.

#### log_error
```bash
log_error "message" [context...]
```
Log an ERROR level message. Does NOT exit the script. ERROR and CRITICAL are always logged,
regardless of `LOG_LEVEL`.

#### log_debug
```bash
log_debug "message" [context...]
```
Log a DEBUG level message. Only outputs when `LOG_LEVEL=DEBUG` is set before sourcing.

#### log_critical
```bash
log_critical "message" [context...]
```
Log a CRITICAL level message for severe errors.

#### log_notice
```bash
log_notice "message" [context...]
```
Log a NOTICE level message. Use for significant but non-warning events:
service started, task completed, configuration loaded, failover successful.

#### log_success _(deprecated)_
```bash
log_success "message" [context...]
```
Deprecated alias for `log_notice()`. Still available; removal is deferred to a later
major release. Use `log_notice()` in new code.

### Structured Logging Functions

#### log_info_structured
```bash
log_info_structured "message" "FIELD1=value1" "FIELD2=value2"
```
Log with KEY=VALUE fields. The fields are appended to the message text in brackets - they are
not sent as separate journal fields. Under systemd, search them with
`journalctl -u <unit> --grep 'KEY=VALUE'`.

**Example:**
```bash
log_info_structured "Failover completed" \
    "FROM_INTERFACE=eth0" \
    "TO_INTERFACE=lte1" \
    "DURATION_MS=234"
# [12:00:00] [INFO] Failover completed [FROM_INTERFACE=eth0 TO_INTERFACE=lte1 DURATION_MS=234]
```

Similar functions: `log_notice_structured`, `log_error_structured` (same bracketed format;
`log_error_structured` is never filtered), and `log_warning_structured`,
`log_debug_structured`, `log_critical_structured` (fields appended without brackets, like the
context arguments of `log_info`). With `LOG_FORMAT=json` all of them write JSON objects.

### JSON Logging

#### log_json
```bash
log_json "level" "message" [fields...]
```
Write the log entry as a single-line JSON object, following the [output channel rules](#output-channels):
stderr in a terminal, the journal under systemd, the file (`LOG_FILE`, default
`${LOG_DIR}/script.json`) only with `LOG_TO_FILE=true` or `LOG_TO_STDOUT=false`. Without
`secure-file-utils.sh` the file is written with a plain append.

Called directly, `log_json` is not filtered by `LOG_LEVEL`. With `LOG_FORMAT=json`, all
`log_*` functions use it and are filtered as usual.

Each argument is one field, and its value may contain spaces: `"reason=No space left"`. Pass
several fields as several arguments. An argument without `=` does not appear in the JSON.

**Example:**
```bash
log_json "INFO" "Request completed" "status=200" "duration=45ms"
# {"timestamp":"2025-01-01T12:00:00+00:00","level":"INFO","message":"Request completed","hostname":"web01","script":"api","env":"prod","pid":4242,"status":"200","duration":"45ms"}
```

### Convenience Aliases

For backward compatibility:
- `log()` - Generic log: if the first argument is a level name (DEBUG, INFO, NOTICE, WARNING, WARN, ERROR, CRITICAL) it is used as the level, otherwise INFO
- `info()` - Alias for log_info
- `notice()` - Alias for log_notice
- `warn()` / `warning()` - Alias for log_warning
- `error()` - Alias for log_error
- `debug()` - Alias for log_debug
- `critical()` - Alias for log_critical
- `success()` - Alias for log_notice with ✓ prefix (was log_info in v1.x)
- `failure()` - Wrapper with ✗ prefix

A function of one of these names that your script defined **before** sourcing is kept and not
exported. An `error()` that ends the script goes on ending it. The `log_*` functions are always
defined when you source `logging.sh` yourself.

`retry.sh`, `alerts.sh`, `smart-alerts.sh` and `path-calculator.sh` load `logging.sh` on their
own. If your script already has one of `log_debug`, `log_info`, `log_warning` or `log_error`
(your own, or those of `simple-logging.sh`), they do not load it and log through your functions.

### Utility Functions

#### rotate_log
```bash
rotate_log "/path/to/logfile.log"
```
Manually trigger log rotation with gzip compression. The file becomes
`logfile.log.YYYYMMDD-HHMMSS.gz`. Only files of this name pattern in the same directory count
towards `LOG_ROTATE_COUNT` and are deleted; rotations made by logrotate are not touched.

#### check_log_rotation
```bash
check_log_rotation ["/path/to/logfile.log"]
```
Rotate the file (default: `LOG_FILE`, else `${LOG_DIR}/script.log`) once it exceeds
`LOG_ROTATE_SIZE`. Rotation is never automatic - call this yourself, in a long-running script
for example once per loop.

`LOG_ROTATE_SIZE` is a number of bytes or a number with `K`, `M` or `G` (`10M`, `10m`, `10MB` and
`10MiB` are the same). Any other value is logged as an error, and the file is not rotated.

#### json_escape
```bash
escaped=$(json_escape "string with \"quotes\"")
```
Escape a string for safe JSON embedding, control characters included.

#### get_log_level_value
```bash
value=$(get_log_level_value "WARNING")  # Returns 3
```
Convert level string to numeric value for comparison.

## Configuration

### Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `LOG_LEVEL` | `INFO` | Minimum level: DEBUG, INFO, NOTICE, WARNING, ERROR, CRITICAL. Read at source time |
| `LOG_FORMAT` | `standard` | Output format: standard, json, compact |
| `LOG_TO_STDOUT` | `true` | Console output on/off. Despite the name, console output goes to **stderr**. Ignored under systemd (the journal always gets the line) |
| `LOG_TO_FILE` | `false` | Also write `LOG_FILE` (opt-in). A terminal run with `LOG_TO_STDOUT=false` writes the file regardless |
| `LOG_FILE` | `${LOG_DIR}/script.log` | Log file path, used only with `LOG_TO_FILE=true` or `LOG_TO_STDOUT=false` (`log_json` defaults to `${LOG_DIR}/script.json`) |
| `LOG_DIR` | `/var/log` | Log directory |
| `LOG_ROTATE_SIZE` | `10M` | Size from which `check_log_rotation` rotates: bytes, or with `K`, `M`, `G` |
| `LOG_ROTATE_COUNT` | `5` | Number of rotated logs to keep |
| `LOG_PERFORMANCE` | `false` | Log a metrics line at exit (sets an EXIT trap). Must be set **before** sourcing |
| `APP_ENV` | (auto-detected) | Override environment: prod, dev, test |
| `CORRELATION_ID` | (auto-generated) | Request tracking ID. Read-only after sourcing |
| `SCRIPT_NAME` | (auto-detected) | Script name in JSON entries (`"script"`); not the journal identifier |

> **Source-time initialization**: These defaults are applied with `:=` when
> `logging.sh` is **sourced**. Set your overrides *before* the `source` line —
> assignments like `LOG_TO_STDOUT="${LOG_TO_STDOUT:-false}"` placed *after*
> sourcing are dead code, because the variable is already set. `LOG_LEVEL`,
> `LOG_PERFORMANCE`, `APP_ENV` and `CORRELATION_ID` are evaluated only at
> source time; changing them afterwards has no effect (`CORRELATION_ID` is
> read-only and the assignment fails).

`LOG_TO_JOURNAL` no longer exists. Setting `LOG_TO_JOURNAL=true` prints a one-time warning on
stderr when the library is sourced and is otherwise ignored.

### Command Substitution Is Safe

Before v3.0.0, `log_*` printed to stdout, so a function that logged while its output was
captured with `value=$(func)` returned the log line as part of the value. v3.0.0 fixes this by
design: log output never touches stdout.

```bash
get_wan_ip() {
    log_warning "eth0 has no IP, using cached value"   # stderr - not captured
    cat /var/cache/last-ip
}
wan_ip=$(get_wan_ip)   # contains only the IP
```

Existing `log_* ... >&2` workarounds are harmless and can be removed.

### Log Levels (RFC 5424 aligned)

| Level | Value | Journal priority | Use For |
|-------|-------|------------------|---------|
| DEBUG | 0 | debug (`<7>`) | Detailed debugging information |
| INFO | 1 | info (`<6>`) | General operational messages |
| NOTICE | 2 | notice (`<5>`) | Significant events, milestones |
| WARNING | 3 | warning (`<4>`) | Warning conditions, degraded state |
| ERROR | 4 | err (`<3>`) | Error conditions, failed operations |
| CRITICAL | 5 | crit (`<2>`) | Critical failures, immediate action required |

Under systemd every line carries its priority, so `journalctl -p <priority>` filters as expected.

**When to use NOTICE vs INFO:**
- `log_info` → routine operations (loop iterations, file reads, checks)
- `log_notice` → significant events (service started, task completed, failover succeeded)

### Level Filtering

```bash
export LOG_LEVEL="WARNING"  # Before sourcing: only WARNING, ERROR, CRITICAL will be logged
source /path/to/logging.sh

log_debug "This won't appear"
log_info "This won't appear"
log_warning "This will appear"
log_error "This will appear"
```

## Examples

### systemd Service Logging

```bash
#!/bin/bash
set -uo pipefail

export LOG_LEVEL="INFO"
source /opt/toolkit/foundation/logging.sh

log_info "Service starting"

# Your service logic here

log_notice "Service ready"
```

No journal setting is needed: stderr of a systemd service is the journal, and each line gets its
priority. Unit file excerpt:

```ini
[Service]
ExecStart=/opt/my-service/run.sh
# Optional: makes 'journalctl -t my-service' work (default: the process name)
SyslogIdentifier=my-service
```

View logs:
```bash
journalctl -u my-service -f            # all entries of the unit
journalctl -u my-service -p warning    # WARNING, ERROR, CRITICAL only
journalctl -u my-service --grep 'TO_INTERFACE=lte1'   # structured fields
```

### JSON Log Aggregation

```bash
#!/bin/bash
export LOG_FORMAT="json"
export LOG_TO_FILE="true"
export LOG_FILE="/var/log/app/events.json"
source /path/to/logging.sh

log_info "Event processed" "event_id=12345" "type=order"
# {"timestamp":"...","level":"INFO","message":"Event processed","hostname":"...","script":"...","env":"prod","pid":1234,"event_id":"12345","type":"order"}
```

The JSON line also goes to stderr (or the journal); set `LOG_TO_STDOUT=false` for file-only
output in a terminal run.

### Correlation ID Tracking

```bash
#!/bin/bash
# Auto-generated if unset; to set it, do so BEFORE sourcing (read-only afterwards)
export CORRELATION_ID="req-$(uuidgen)"
source /path/to/logging.sh

log_info "Request started" "correlation_id=${CORRELATION_ID}"
# ... processing ...
log_info "Request completed" "correlation_id=${CORRELATION_ID}"
```

`CORRELATION_ID` is exported to child processes but not added to log lines automatically - pass
it as a field where you need it for tracing.

### Performance Metrics

```bash
#!/bin/bash
export LOG_PERFORMANCE="true"                  # BEFORE sourcing - sets the EXIT trap
export LOG_FILE="/var/log/batch/batch.log"     # where the metrics line goes in a terminal run
source /path/to/logging.sh

log_info "Starting batch job"
# ... work ...
log_info "Batch complete"

# On exit, logs at INFO level:
# [2025-01-01 12:00:45] [INFO] Script completed | Duration: 45s (45210ms) | Logs: 2 | Errors: 0 | Warnings: 0 | Notices: 0
```

The metrics line is not printed on the console: under systemd it goes to the journal, in a
terminal run to `LOG_FILE`. As an INFO line it is filtered out when `LOG_LEVEL` is above INFO. The EXIT trap replaces any EXIT trap set before sourcing, and an EXIT
trap you set after sourcing replaces it; in that case call `log_performance` from your own trap.
The script's exit status is preserved.

## Migrating from v2.x

v3.0.0 reworks the output channels. Check each point that applies to your scripts:

| You used / relied on | v2.x behavior | v3.0.0 behavior | What to do |
|----------------------|---------------|-----------------|------------|
| Capturing logs via stdout (`./job.sh > job.log`, `./job.sh \| tee job.log`) | Console lines on stdout | Console lines on stderr | Redirect stderr too: `./job.sh > job.log 2>&1`, `./job.sh 2>&1 \| tee job.log`, or use `LOG_TO_FILE=true` |
| `log_* ... >&2` inside captured functions | Needed to keep `$(...)` clean | Logs never reach stdout | Nothing; the redirect can be removed |
| The log file being written automatically | Every line also went to `LOG_FILE` (default `${LOG_DIR}/script.log`; JSON: `script.json`) | File only with `LOG_TO_FILE=true` (or a terminal run with `LOG_TO_STDOUT=false`) | Set `LOG_TO_FILE=true` (and `LOG_FILE`) before sourcing |
| `LOG_TO_JOURNAL=true` | Sent lines via `systemd-cat`/`logger` | Removed; one-time warning, then ignored | Remove it. Under systemd stderr is the journal; outside systemd use `LOG_TO_FILE=true` |
| Calling `log_to_journald_modern`, `_structured` or `_legacy` | Existed | Removed (command not found) | Use the regular `log_*` / `log_*_structured` functions |
| Structured fields as journal fields (`journalctl FIELD=value`) | With `LOG_TO_JOURNAL=true`, `log_*_structured` sent fields (and `CORRELATION_ID`) as journald fields via `logger --journald` | Appended to the message text; no `CORRELATION_ID` field | `journalctl -u <unit> --grep 'FIELD=value'`; pass the correlation ID as a field if you need it |
| `journalctl -t <SCRIPT_NAME>` | Identifier was `SCRIPT_NAME` | Identifier is the process name or `SyslogIdentifier=` | Use `journalctl -u <unit>`, or set `SyslogIdentifier=` in the unit |
| Duplicate journal entries (stdout plus `LOG_TO_JOURNAL`) under systemd | Two entries per line, stdout ones at priority info | One entry per line with the correct priority | Nothing |
| Metrics line at exit | On by default (`LOG_PERFORMANCE=true`), EXIT trap set by sourcing | Off by default; no EXIT trap unless enabled | Set `LOG_PERFORMANCE=true` **before** sourcing if you want it |
| `log_success` | Deprecated, announced for removal in v3.0.0 | Still available; removal deferred to a later major release | Switch to `log_notice` |
| Bash 4.0/4.1 | Supported | Bash 4.2+ required | Upgrade Bash |

`simple-logging.sh` is unchanged: its `log_info`, `log_success` and `log_debug` still print to
stdout.

---

<a id="simple-loggingsh"></a>

# simple-logging.sh (v1.2.2)

Lightweight logging library for git hooks, simple scripts, and cross-platform use.

## Quick Start

```bash
#!/bin/bash

SCRIPT_NAME="my-hook"  # set before sourcing
source /path/to/foundation/simple-logging.sh

log_info "Hook started"
log_success "All checks passed"
```

## Installation

```bash
# IMPORTANT: Set SCRIPT_NAME before sourcing
SCRIPT_NAME="my-script"
source /path/to/bash-production-toolkit/src/foundation/simple-logging.sh
```

`SCRIPT_NAME` is used at source time for the default log file and the syslog tag. Later changes have
no effect on them.

## API Reference

### log_info
```bash
log_info "message"
```
Log INFO level message with ℹ️ emoji.

### log_success
```bash
log_success "message"
```
Log SUCCESS message with ✅ emoji.

### log_warning
```bash
log_warning "message"
```
Log WARNING message with ⚠️ emoji.

### log_error
```bash
log_error "message"
```
Log ERROR message with ❌ emoji.

### log_debug
```bash
log_debug "message"
```
Log DEBUG message with 🔍 emoji. Only shown when `LOG_LEVEL=DEBUG`.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `SCRIPT_NAME` | basename of script | Script identifier |
| `LOG_FILE` | `~/.cache/bash-toolkit/${SCRIPT_NAME}.log` | Log file path |
| `LOG_TAG` | `${SCRIPT_NAME}` | Tag for syslog |
| `LOG_LEVEL` | `INFO` | Minimum level: DEBUG, INFO, WARNING, ERROR |

## Examples

### Git Pre-commit Hook

```bash
#!/bin/bash

SCRIPT_NAME="pre-commit"
source /path/to/simple-logging.sh

log_info "Running pre-commit checks"

if ! shellcheck scripts/*.sh; then
    log_error "ShellCheck found issues"
    exit 1
fi

log_success "All checks passed"
```

### Cross-Platform Script

```bash
#!/bin/bash
# Works on Linux and macOS

SCRIPT_NAME="backup"
source /path/to/simple-logging.sh

log_info "Starting backup"

if [[ "$(uname)" == "Darwin" ]]; then
    log_debug "Running on macOS"
else
    log_debug "Running on Linux"
fi

log_success "Backup complete"
```

## Comparison: logging.sh vs simple-logging.sh

| Feature | logging.sh | simple-logging.sh |
|---------|------------|-------------------|
| Size | ~750 lines | ~250 lines |
| Console channel | stderr (all levels) | stdout (info, success, debug), stderr (warning, error) |
| Journal integration | ✅ stderr is the journal under systemd, priority per line | via optional `logger` (syslog) |
| JSON output | ✅ | ❌ |
| Log rotation | ✅ | ❌ |
| Performance metrics | ✅ | ❌ |
| Structured fields | ✅ | ❌ |
| Emoji output | ❌ | ✅ |
| Cross-platform | Linux only | Linux + macOS |
| Dependencies | Bash 4.2+, coreutils; optional secure-file-utils.sh, uuidgen | Bash 4.0+, secure-file-utils.sh; optional logger |
| Best for | Daemons, services | Hooks, utilities |

## See Also

- [ARCHITECTURE.md](../ARCHITECTURE.md) - Dependency information
- [SECURE_FILE_UTILS.md](SECURE_FILE_UTILS.md) - Used by simple-logging.sh
- [ERROR_HANDLING.md](ERROR_HANDLING.md) - Uses logging.sh
