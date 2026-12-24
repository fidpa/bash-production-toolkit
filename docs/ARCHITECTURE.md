# Architecture

This document describes the design patterns, dependencies, and conventions used across the bash-production-toolkit libraries.

## Dependency Graph

```
┌─────────────────────────────────────────────────────────────┐
│                      YOUR SCRIPT                            │
└─────────────────────────────────────────────────────────────┘
                              │
         ┌────────────────────┼────────────────────┐
         ▼                    ▼                    ▼
┌─────────────────┐  ┌─────────────────┐  ┌─────────────────┐
│  smart-alerts   │  │ error-handling  │  │ device-detection│
│    (v2.3.0)     │  │    (v1.1.1)     │  │    (v2.0.0)     │
└────────┬────────┘  └────────┬────────┘  └─────────────────┘
         │                    │
         ▼                    ▼
┌─────────────────┐  ┌─────────────────┐
│     alerts      │  │    logging      │◄─────────────────────┐
│    (v2.2.0)     │  │    (v3.1.0)     │                      │
└────────┬────────┘  └────────┬────────┘                      │
         │                    │                               │
         ▼                    ▼                               │
┌─────────────────────────────────────────┐          ┌────────┴────────┐
│         secure-file-utils (v2.0.0)      │          │ path-calculator │
│              (FOUNDATION)               │          │    (v1.1.0)     │
└─────────────────────────────────────────┘          └─────────────────┘
```

### Dependency Matrix

| Library | Required Dependencies | Optional Dependencies |
|---------|----------------------|----------------------|
| **secure-file-utils.sh** | (none) | - |
| **logging.sh** | (none) | secure-file-utils.sh |
| **simple-logging.sh** | secure-file-utils.sh | - |
| **error-handling.sh** | logging.sh | - |
| **alerts.sh** | (none) | logging.sh, secure-file-utils.sh |
| **smart-alerts.sh** | jq, alerts.sh | logging.sh, secure-file-utils.sh |
| **device-detection.sh** | (none) | yq |
| **path-calculator.sh** | (none) | logging.sh |
| **retry.sh** | (none) | logging.sh |

## Include Guard Pattern

All libraries use include guards to prevent double-sourcing:

```bash
# At the top of each library
[[ -n "${_LIBRARY_NAME_LOADED:-}" ]] && return 0
readonly _LIBRARY_NAME_LOADED=true
```

This allows safe multiple sourcing:

```bash
# Both files source logging.sh - no conflict
source /path/to/logging.sh
source /path/to/error-handling.sh  # Also sources logging.sh internally
```

### Guard Variables

| Library | Guard Variable |
|---------|---------------|
| logging.sh | `_LOGGING_LOADED` |
| simple-logging.sh | `_SIMPLE_LOGGING_LOADED` |
| secure-file-utils.sh | `_SECURE_FILE_UTILS_LOADED` |
| error-handling.sh | `_ERROR_HANDLING_LOADED` |
| alerts.sh | `MONITORING_ALERTS_LOADED` |
| smart-alerts.sh | `SMART_ALERTS_LOADED` |
| device-detection.sh | `DEVICE_DETECTION_LOADED` |
| path-calculator.sh | `PATH_CALCULATOR_LOADED` |
| retry.sh | `RETRY_LOADED` |

## Error Handling Philosophy

### Libraries vs Scripts

**Libraries** (this toolkit):
- Set NO file-scope shell flags (`set -e`/`-u`/`-o pipefail`) and no file-scope `umask` — a sourced library must not change the caller's shell options
- Install no traps on load — an EXIT trap is opt-in (`LOG_PERFORMANCE=true`) or chained onto the caller's (`sfu_setup_wd_protection`), and `set -E` only comes with an explicit `set_error_traps` call
- Keep stdout free for return values — log output goes to stderr
- Written to be `set -u` clean, so they load safely under any caller flags
- Return error codes instead of exiting
- Never call `exit` directly
- Provide error messages via dedicated error functions

**Scripts** (your code):
- Use `set -uo pipefail` (explicit error handling)
- Handle library return codes appropriately
- Decide when to exit

### Return Code Convention

| Code | Meaning |
|------|---------|
| 0 | Success |
| 1 | General error / invalid input |
| 10 | Network error |
| 20 | Docker error |
| 30 | Filesystem error |
| 40 | Permission error |
| 50 | Configuration error |
| 60 | Service error |

## State Management

### State Directories

`alerts.sh` and `smart-alerts.sh` look for their state directory in this order:

1. `STATE_DIR` or `SMART_ALERT_STATE_DIR`, if set
2. `STATE_DIRECTORY`, which systemd sets for units with `StateDirectory=` (the first of several
   entries). `smart-alerts.sh` uses the subdirectory `smart-alerts/` in it
3. `/var/lib/alerts` or `/var/lib/smart-alerts`

A script with state of its own can do the same:

```bash
STATE_DIR="${STATE_DIRECTORY:-/var/lib/myapp}"
STATE_DIR="${STATE_DIR%%:*}"   # several StateDirectory= entries are separated by colons
mkdir -p "${STATE_DIR}"
```

### Atomic State Updates

All state file writes use atomic patterns via `secure-file-utils.sh`:

```bash
# Atomic write: temp file → chmod → mv
sfu_write_file "${new_state}" "${STATE_DIR}/state.json"
```

This prevents:
- Partial writes during crash
- Race conditions between readers/writers
- Corrupted state files

## Logging Integration

### Fallback Pattern

A library that uses logging.sh optionally must not replace functions of the script that
sources it. It announces itself as a dependency, and defines a fallback for each function
that is still missing:

```bash
# logging.sh loads nothing if the script already has log_* functions
_LOGGING_AS_DEPENDENCY=true source "${LIB_DIR}/../foundation/logging.sh" 2>/dev/null || true

declare -F log_info >/dev/null  || log_info()  { echo "[INFO] $*" >&2; }
declare -F log_error >/dev/null || log_error() { echo "[ERROR] $*" >&2; }
```

Fallbacks write to stderr and return 0: a trailing `[[ ... ]] && echo` returns 1 and ends a
script that runs with `set -e`.

## Configuration Pattern

### Environment Variables

All configuration uses environment variables with sensible defaults:

```bash
# Pattern: ${VAR:-default}
LOG_LEVEL="${LOG_LEVEL:-INFO}"
LOG_DIR="${LOG_DIR:-/var/log}"
STATE_DIR="${STATE_DIR:-/var/lib/myapp}"
```

### Configuration Precedence

1. Environment variable (highest priority)
2. Config file (if supported)
3. Built-in default (lowest priority)

## External Dependencies

### Required System Utilities

All libraries assume these are available:
- `date`, `mkdir`, `chmod`, `mv`, `rm`
- `basename`, `dirname`, `realpath`
- `cat`, `grep`, `sed`

### Optional External Tools

| Tool | Used By | Purpose |
|------|---------|---------|
| `jq` | smart-alerts.sh | JSON processing |
| `curl` | alerts.sh | HTTP requests (webhook delivery) |
| `yq` | device-detection.sh | YAML parsing |
| `stat` | logging.sh | Journal detection (`/proc/<pid>/fd/2` against `JOURNAL_STREAM`) |
| `logger` | simple-logging.sh | syslog integration |
| `uuidgen` | logging.sh | Correlation ID generation |
| `md5sum` | alerts.sh | Content hashing |
| `gzip` | logging.sh | Log rotation compression |

## Source Order

When using multiple libraries, source in dependency order:

```bash
#!/bin/bash
set -uo pipefail

TOOLKIT="/path/to/bash-production-toolkit/src"

# 1. Foundation (no dependencies)
source "${TOOLKIT}/foundation/secure-file-utils.sh"
source "${TOOLKIT}/foundation/logging.sh"

# 2. Libraries that depend on foundation
source "${TOOLKIT}/foundation/error-handling.sh"

# 3. Monitoring (depends on foundation)
source "${TOOLKIT}/monitoring/alerts.sh"
source "${TOOLKIT}/monitoring/smart-alerts.sh"

# 4. Utilities (mostly independent)
source "${TOOLKIT}/utilities/device-detection.sh"
source "${TOOLKIT}/utilities/path-calculator.sh"
```

Note: Include guards make the order less critical, but sourcing in dependency order is cleaner.

## Naming Conventions

### Functions

| Library | Prefix | Example |
|---------|--------|---------|
| secure-file-utils.sh | `sfu_` | `sfu_write_file` |
| alerts.sh | `send_` | `send_alert` |
| smart-alerts.sh | `sa_` | `sa_register_event` |
| path-calculator.sh | `pc_` (internal) | `calculate_relative_path` |
| device-detection.sh | (none) | `detect_device` |
| logging.sh | `log_` | `log_info` |

### Internal Functions

Internal functions use underscore prefix:

```bash
_sfu_error()              # Internal to secure-file-utils.sh
_send_webhook_message()   # Internal to alerts.sh
_detect_by_ip()           # Internal to device-detection.sh
```

## Testing

### Self-Test Pattern

Some libraries include self-tests when run directly:

```bash
# Run library self-test
bash /path/to/path-calculator.sh

# With verbose output
VERBOSE=true bash /path/to/path-calculator.sh
```

### Test Your Integration

```bash
#!/bin/bash
set -uo pipefail

source /path/to/logging.sh

# Test logging
log_info "Test message"
log_error "Test error"
log_debug "Debug (only shown if LOG_LEVEL=DEBUG)"
```

## Performance Considerations

### Function Export

Only `logging.sh` exports functions for subprocess visibility:

```bash
export -f log_info log_error log_warning log_debug
```

Other libraries expect to be sourced in the same shell.

### Caching

- `device-detection.sh` caches detection results in `_DETECTED_DEVICE`
- `logging.sh` caches `CORRELATION_ID` for the session

### File I/O

- Atomic writes add ~5ms overhead vs direct echo
- Worth it for data integrity
- Use direct writes only for truly temporary data
