# Bash Production Toolkit Documentation

## ⚡ TL;DR

10 production-ready Bash libraries: logging.sh (journal-aware, JSON, 6-level), secure-file-utils.sh (atomic writes), alerts.sh (webhook alerts, rate-limited), device-detection.sh (multi-host), retry.sh (exponential backoff). Source what you need, use immediately.

---

A collection of production-ready Bash libraries for logging, file operations, error handling, alerting, and system detection.

## Quick Start

```bash
#!/bin/bash
set -uo pipefail

# Source the libraries you need
source /path/to/bash-production-toolkit/src/foundation/logging.sh
source /path/to/bash-production-toolkit/src/foundation/secure-file-utils.sh

log_info "Application started"
sfu_write_file "config data" "/var/lib/myapp/config.txt" "644"
log_notice "Configuration saved"
```

## Installation

Clone the repository:

```bash
git clone https://github.com/fidpa/bash-production-toolkit.git
cd bash-production-toolkit
```

Source libraries in your scripts:

```bash
TOOLKIT_DIR="/path/to/bash-production-toolkit/src"
source "${TOOLKIT_DIR}/foundation/logging.sh"
```

## Library Overview

| Library | Purpose | Use When |
|---------|---------|----------|
| [logging.sh](foundation/LOGGING.md) | Structured logging on stderr with journal priorities under systemd, JSON, opt-in log file with rotation | Production daemons, systemd services |
| [simple-logging.sh](foundation/LOGGING.md#simple-loggingsh) | Lightweight logging with emoji | Git hooks, simple scripts, cross-platform |
| [secure-file-utils.sh](foundation/SECURE_FILE_UTILS.md) | Atomic file operations | Writing config files, state files, metrics |
| [error-handling.sh](foundation/ERROR_HANDLING.md) | Domain-specific error handlers | Docker, network, systemd error recovery |
| [alerts.sh](monitoring/ALERTS.md) | Generic webhook alerts with rate limiting | Monitoring, alerting systems |
| [smart-alerts.sh](monitoring/SMART_ALERTS.md) | Event tracking with grace periods | Flap prevention, intelligent alerting |
| [device-detection.sh](utilities/DEVICE_DETECTION.md) | Multi-device detection | Scripts running on multiple hosts |
| [backup-safety.sh](utilities/BACKUP_SAFETY.md) | Backup target validation, mountpoint checks | Backup scripts |
| [path-calculator.sh](utilities/PATH_CALCULATOR.md) | Path utilities for documentation | Link validation, markdown tools |
| [retry.sh](utilities/RETRY.md) | Exponential backoff and bounded retry | Network calls, reconnect loops, flaky commands |

## Library Selection Guide

### I need to...

**Log messages from a systemd service**
→ Use [logging.sh](foundation/LOGGING.md); under systemd it writes to the journal with real priorities, no setting needed

**Write a simple git hook**
→ Use [simple-logging.sh](foundation/LOGGING.md#simple-loggingsh) (lightweight, cross-platform)

**Write files atomically (prevent corruption)**
→ Use [secure-file-utils.sh](foundation/SECURE_FILE_UTILS.md)

**Handle Docker container failures**
→ Use [error-handling.sh](foundation/ERROR_HANDLING.md) with `handle_docker_error`

**Send webhook alerts without spam** (Mattermost/Slack/Discord)
→ Use [alerts.sh](monitoring/ALERTS.md) with rate limiting

**Avoid alert flapping (brief outages)**
→ Use [smart-alerts.sh](monitoring/SMART_ALERTS.md) with grace periods

**Detect which server my script runs on**
→ Use [device-detection.sh](utilities/DEVICE_DETECTION.md)

**Validate backup targets before writing**
→ Use [backup-safety.sh](utilities/BACKUP_SAFETY.md) with mountpoint checks

**Calculate relative paths between files**
→ Use [path-calculator.sh](utilities/PATH_CALCULATOR.md)

**Retry a flaky command or keep a connection alive**
→ Use [retry.sh](utilities/RETRY.md) with exponential backoff

## Architecture

See [ARCHITECTURE.md](ARCHITECTURE.md) for:
- Dependency graph between libraries
- Include guard patterns
- Error handling philosophy
- State management patterns

## Directory Structure

```
src/
├── foundation/           # Core libraries (no external dependencies)
│   ├── logging.sh        # Structured logging (v3.1.0)
│   ├── simple-logging.sh # Lightweight logging (v1.2.1)
│   ├── secure-file-utils.sh  # Atomic file ops (v2.0.0)
│   └── error-handling.sh # Error handlers (v1.1.1)
├── monitoring/           # Alerting libraries
│   ├── alerts.sh         # Webhook alerts (v2.2.0)
│   └── smart-alerts.sh   # Event tracking (v2.3.0)
└── utilities/            # Helper libraries
    ├── backup-safety.sh      # Backup target validation (v2.0.0)
    ├── device-detection.sh   # Device detection (v2.0.0)
    ├── path-calculator.sh    # Path utilities (v1.1.0)
    └── retry.sh              # Retry & backoff (v1.1.0)
```

## Requirements

- Bash 4.2+ (`logging.sh` uses `declare -g` and `printf %(...)T`)
- Standard Unix utilities: `date`, `mkdir`, `chmod`, `mv`
- `jq` for smart-alerts.sh (it refuses to load without it)
- Optional: `curl` (for webhook alerts)
- Optional: `logger` (journal output of `simple-logging.sh`)

## Compatibility

- Linux (primary target)
- macOS (simple-logging.sh; path-calculator.sh needs GNU `realpath` from coreutils)
- Works with `set -uo pipefail` (explicit error handling)

## License

MIT License - See [LICENSE](../LICENSE) for details.

## Documentation Index

### Getting Started
- [SETUP.md](SETUP.md) - Installation, configuration, systemd integration
- [TROUBLESHOOTING.md](TROUBLESHOOTING.md) - Common issues and solutions
- [ARCHITECTURE.md](ARCHITECTURE.md) - Library dependencies and patterns

### Foundation Libraries
- [LOGGING.md](foundation/LOGGING.md) - logging.sh and simple-logging.sh
- [SECURE_FILE_UTILS.md](foundation/SECURE_FILE_UTILS.md) - Atomic file operations
- [ERROR_HANDLING.md](foundation/ERROR_HANDLING.md) - Domain error handlers

### Monitoring Libraries
- [ALERTS.md](monitoring/ALERTS.md) - Webhook alerts with rate limiting
- [SMART_ALERTS.md](monitoring/SMART_ALERTS.md) - Event tracking with grace periods

### Utility Libraries
- [DEVICE_DETECTION.md](utilities/DEVICE_DETECTION.md) - Multi-device detection
- [PATH_CALCULATOR.md](utilities/PATH_CALCULATOR.md) - Path calculation utilities
- [BACKUP_SAFETY.md](utilities/BACKUP_SAFETY.md) - Backup target validation
- [RETRY.md](utilities/RETRY.md) - Retry & backoff utilities

### Examples
- [Examples README](../examples/README.md) - Ready-to-run example scripts

## See Also

- [Back to Root README](../README.md)
- [Source Libraries](../src/README.md)
- [Examples](../examples/README.md)
- [Contributing](../CONTRIBUTING.md)
- [License](../LICENSE)
