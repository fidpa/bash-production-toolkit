# Utility Libraries

## ⚡ TL;DR

Helper libraries for specialized tasks: backup-safety.sh (mountpoint validation, target checks), device-detection.sh (multi-device routing, hostname-based), path-calculator.sh (relative paths for markdown links), retry.sh (exponential backoff, bounded retry). Domain-specific utilities for production scripts.

---

## Overview

Utility libraries provide specialized helper functions for production systems:

- **Backup Safety** - Validate backup targets, prevent data loss
- **Device Detection** - Multi-device support with hostname-based routing
- **Path Utilities** - Relative path calculation for documentation tools
- **Retry & Backoff** - Resilient retries for unreliable operations

## Libraries

### backup-safety.sh

**Purpose**: Backup target validation and mountpoint checks

**Key Features**:
- Mountpoint validation (prevent backup to unmounted drives)
- Refuses targets on the root partition (unless `BACKUP_ALLOW_ROOT=true`)
- Target directory validation (existence, writability)
- Disk space checks (prevent backup failures due to full disk)

There is no locking: a script that must not run twice at the same time needs its own lock.

**Key Functions**:
```bash
check_backup_target "path" [min_gb] [verbose]   # All checks, returns 1 if one fails
pre_backup_checks "path" [min_gb]               # Same, with verbose output
check_mountpoint "path"                         # Is something mounted exactly here?
is_on_root_partition "path"                     # Also for a path that does not exist yet
require_not_on_root "path"                      # Error if it is
get_backup_path "subpath"                       # Path below BACKUP_BASE_DIR
```

**Documentation**: [BACKUP_SAFETY.md](../../docs/utilities/BACKUP_SAFETY.md)

---

### device-detection.sh

**Purpose**: Multi-device identification and routing

**Key Features**:
- Device detection by registered patterns, config file, hostname and IP
- Architecture detection (`arm64`, `x86_64`, `armv7l`)
- Commands that run only on one device, or on all but one

**Key Functions**:
```bash
detect_device                                   # Get current device name
register_device "hostname_pattern" "device_id"  # Add a mapping
on_device "device_id" command [args...]         # Run only on this device
not_on_device "device_id" command [args...]     # Run on all others
get_device_architecture                         # Get CPU architecture
get_device_info [field]                         # hostname, ip, arch, os, kernel
```

**Configuration**:
```bash
DEVICE_CONFIG_FILE="/etc/myapp/devices.yml"     # Optional, needs yq
DEVICE_OVERRIDE="my-server"                     # Optional, for testing
```

**Documentation**: [DEVICE_DETECTION.md](../../docs/utilities/DEVICE_DETECTION.md)

---

### path-calculator.sh

**Purpose**: Relative path calculation for documentation tools

**Key Features**:
- Calculate relative paths between two files
- Markdown-aware (useful for documentation link generation)
- Paths relative to a project root (nearest parent with `.git`)

**Key Functions**:
```bash
calculate_relative_path "from_path" "to_path"   # Calculate relative path
to_project_relative "path" [project_root]       # Path below the project root
normalize_markdown_path "path"                  # Drop the anchor, add .md
validate_path_exists "path" [type]              # Check that it exists
calculate_path_depth "path"                     # Number of directories
is_docs_path "path" [docs_dir]                  # Is it below the docs directory?
```

**Documentation**: [PATH_CALCULATOR.md](../../docs/utilities/PATH_CALCULATOR.md)

---

### retry.sh

**Purpose**: Resilient retry primitives for unreliable operations

**Key Features**:
- Exponential backoff (`base * 2^attempt`), capped, overflow-safe
- Optional jitter to avoid thundering-herd retry storms
- Bounded retry wrapper that propagates the command's exit code
- Optional logging.sh integration (plain-echo fallback)

**Key Functions**:
```bash
calculate_backoff "attempt"                     # Delay (s) for an attempt number
retry_with_backoff "max_attempts" cmd [args...] # Retry cmd until success/exhausted
```

**Configuration**:
```bash
RETRY_BASE_DELAY=1    # Base delay in seconds
RETRY_MAX_DELAY=60    # Maximum delay cap
RETRY_JITTER=0        # Max random jitter added (0 = off)
```

**Documentation**: [RETRY.md](../../docs/utilities/RETRY.md)

## Usage Examples

### Backup Safety Validation

```bash
#!/usr/bin/env bash
set -uo pipefail

# Source utility libraries
TOOLKIT="/path/to/bash-production-toolkit/src"
source "${TOOLKIT}/foundation/logging.sh"
source "${TOOLKIT}/utilities/backup-safety.sh"

BACKUP_TARGET="/mnt/backup-drive/daily"

# Mounted, not on the root partition, writable, at least 10 GB free.
# The library prints which check failed
if ! check_backup_target "$BACKUP_TARGET" 10; then
    log_error "Backup target validation failed"
    exit 1
fi

log_info "Starting backup to $BACKUP_TARGET"
if ! rsync -a /data/ "$BACKUP_TARGET/"; then
    log_error "Backup failed"
    exit 1
fi
log_notice "Backup completed successfully"
```

### Multi-Device Detection

```bash
#!/usr/bin/env bash
set -uo pipefail

# Source utility libraries
TOOLKIT="/path/to/bash-production-toolkit/src"
source "${TOOLKIT}/foundation/logging.sh"
source "${TOOLKIT}/utilities/device-detection.sh"

# Own names for own hosts; without a match the built-in patterns apply
register_device "nas-*" "nas"

# Detect once in this shell, so that later calls use the cached result
detect_device >/dev/null
DEVICE=$(detect_device)
log_info "Running on device: $DEVICE"

# Device-specific logic
case "$DEVICE" in
    router)
        log_info "Running on a router - enabling network monitoring"
        enable_network_monitoring=true
        ;;
    nas)
        log_info "Running on a NAS - enabling storage monitoring"
        enable_storage_monitoring=true
        ;;
    *)
        log_warning "Unknown device: $DEVICE - using defaults"
        ;;
esac
```

### Relative Path Calculation

```bash
#!/usr/bin/env bash
set -uo pipefail

# Source utility libraries
TOOLKIT="/path/to/bash-production-toolkit/src"
source "${TOOLKIT}/utilities/path-calculator.sh"

# Calculate relative path for markdown link
FROM_FILE="/home/user/docs/reference/GUIDE.md"
TO_FILE="/home/user/docs/how-to/SETUP.md"

RELATIVE_PATH=$(calculate_relative_path "$FROM_FILE" "$TO_FILE")
echo "Relative path: $RELATIVE_PATH"
# Output: ../how-to/SETUP.md

# Use in markdown link generation
MARKDOWN_LINK="[Setup Guide]($RELATIVE_PATH)"
echo "Markdown link: $MARKDOWN_LINK"
```

### Retry with Backoff

```bash
#!/usr/bin/env bash
set -uo pipefail

# Source utility libraries
TOOLKIT="/path/to/bash-production-toolkit/src"
source "${TOOLKIT}/foundation/logging.sh"
source "${TOOLKIT}/utilities/retry.sh"

export RETRY_BASE_DELAY=2 RETRY_MAX_DELAY=60 RETRY_JITTER=5

# Wait for a dependency to come up (bounded retry)
if retry_with_backoff 8 pg_isready -h db.internal; then
    log_info "Database reachable"
else
    log_error "Database still down after 8 attempts"
    exit 1
fi
```

## Requirements

- **Bash 4.2+** - Required by `logging.sh` and everything that loads it
- **Standard Unix utilities** - coreutils (mkdir, df, mountpoint, realpath)
- **Optional**: `yq` for the YAML device map of device-detection.sh

## Best Practices

1. **Always validate backup targets** - Prevent data loss via mountpoint checks
2. **Use device detection for multi-host scripts** - Avoid hardcoded paths
3. **Detect the device once** - Call `detect_device >/dev/null` at the start; `$(detect_device)` and `on_device` then use the cached result
4. **Resolve paths before comparison** - Use `realpath -m`, or `to_project_relative` below a project root
5. **Add jitter when many clients retry** - Set `RETRY_JITTER>0` to avoid retry storms

## See Also

- [Back to src/](../README.md)
- [Foundation Libraries](../foundation/README.md)
- [Monitoring Libraries](../monitoring/README.md)
- [Setup Guide](../../docs/SETUP.md)
- [Examples](../../examples/README.md)
