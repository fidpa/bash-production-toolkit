# Secure File Utilities (v1.2.0)

Atomic file operations library preventing race conditions, partial writes, and security issues.

## Quick Start

```bash
#!/bin/bash
set -uo pipefail

source /path/to/foundation/secure-file-utils.sh

# Atomic write (content, then target)
sfu_write_file "my config data" "/etc/myapp/config.txt"

# Atomic write with custom permissions
sfu_write_file "secret data" "/etc/myapp/secret.txt" "600"

# Append (in place)
sfu_append_file "$(date): Log entry" "/var/log/myapp.log"
```

## Installation

```bash
source /path/to/bash-production-toolkit/src/foundation/secure-file-utils.sh
```

## Why Atomic Operations?

Standard file writes can fail mid-write:

```bash
# DANGEROUS - can leave partial file on crash
echo "$config" > /etc/myapp/config.txt
```

Atomic operations prevent this:

```bash
# SAFE - file is complete or doesn't exist
sfu_write_file "$config" "/etc/myapp/config.txt"
```

For complete writes (`sfu_write_file`, `sfu_heredoc` in write mode) the library uses: `mktemp` → write → `chmod` → `mv` (atomic on POSIX filesystems). Appends work differently, see [sfu_append_file](#sfu_append_file).

## API Reference

### sfu_write_file

```bash
sfu_write_file "content" "/path/to/target" [permissions]
```

Write content to a file atomically. The content is written exactly as given (`printf '%s'`), **without a trailing newline**. Formats that require one, such as the Prometheus textfile collector (node_exporter rejects such a file with "unexpected end of input stream"), need it passed explicitly as `$'\n'`.

If neither the target directory nor the target is writable, the final move runs as `sudo mv` (non-interactive callers need a matching sudoers rule).

**Parameters:**
| Parameter | Required | Default | Description |
|-----------|----------|---------|-------------|
| content | Yes | - | Content to write |
| target | Yes | - | Target file path |
| permissions | No | 600 | File permissions (octal) |

**Returns:** 0 on success, 1 on error

**Example:**
```bash
# Write config with default permissions (600)
sfu_write_file "key=value" "/etc/myapp/config"

# Write with custom permissions
sfu_write_file "public data" "/var/lib/app/data.txt" "644"

# Write metrics (readable by monitoring, trailing newline required)
sfu_write_file "myapp_queue_length 42"$'\n' "/var/lib/node_exporter/metric.prom" "644"
```

### sfu_append_file

```bash
sfu_append_file "content" "/path/to/target"
```

Append content plus a newline to a file.

When the caller can write the target itself (an existing writable regular file, or a new file in a writable directory), the content is **appended in place** (`>>`, `O_APPEND`):

- An existing file keeps its mode, owner and inode; a new file is created with mode 600
- The cost per call is constant, independent of the file size
- Lines that a concurrent writer appends are not lost
- Not atomic: a crash during the write can leave a partial last line

Symlinks and targets the caller cannot write take the **copy-and-replace** path instead: the target is copied into a private temp file, the content is appended there, and the temp file is moved back with `mv`. `sudo mv` is used only when the target directory is not writable (non-interactive callers need a matching sudoers rule). On this path the target is replaced by a new regular file with mode 600 (a symlink is replaced, not followed). See [Append Process](#append-process).

**Parameters:**
| Parameter | Required | Description |
|-----------|----------|-------------|
| content | Yes | Content to append (a newline is added) |
| target | Yes | Target file path |

**Returns:** 0 on success, 1 on error

**Example:**
```bash
sfu_append_file "$(date): Process started" "/var/log/myapp.log"
```

### sfu_append_line

```bash
sfu_append_line "/path/to/target" "content"
```

Append a single line. Note: **parameter order is reversed** from `sfu_append_file`.

**Parameters:**
| Parameter | Required | Description |
|-----------|----------|-------------|
| target | Yes | Target file path |
| content | Yes | Line to append |

**Example:**
```bash
sfu_append_line "/var/log/events.log" "Event occurred at $(date)"
```

### sfu_heredoc

```bash
sfu_heredoc [--append] [--perms MODE] "/path/to/target" <<'EOF'
Content here
Multiple lines
EOF
```

Write or append heredoc content to a file. Write mode uses `sfu_write_file` (atomic) and ends the file with a newline, like the heredoc itself. Append mode uses `sfu_append_file`.

Empty input is rejected with `Content cannot be empty (heredoc produced no output)`. Called without a target, it prints a usage line and returns 1 (also safe under `set -u`).

**Flags:**
- `--append` - Append instead of overwrite
- `--perms MODE` - File mode in write mode (default: 600); ignored with `--append`

**Returns:** 0 on success, 1 on error

**Example:**
```bash
# Write heredoc (mode 600)
sfu_heredoc "/etc/myapp/config.yaml" <<'EOF'
server:
  port: 8080
  host: localhost
EOF

# Append heredoc
sfu_heredoc --append "/etc/myapp/config.yaml" <<'EOF'
logging:
  level: info
EOF

# Write a world-readable metrics file (ends with the required newline)
sfu_heredoc --perms 644 "/var/lib/node_exporter/textfile_collector/myapp.prom" <<'EOF'
myapp_up 1
EOF
```

### sfu_validate_path

```bash
sfu_validate_path "/user/provided/path" [allowed_base]
```

Validate a path to prevent directory traversal attacks. Both paths are resolved with `realpath -m` (`..` and symlinks resolved, the path need not exist); the target passes if it equals the base or lies below it. A relative path is resolved against the current working directory, not against the base, so prefix user input with the base directory before validating.

**Parameters:**
| Parameter | Required | Default | Description |
|-----------|----------|---------|-------------|
| path | Yes | - | Path to validate |
| allowed_base | No | `/` | Restrict to this directory |

**Returns:** 0 if valid, 1 if invalid (outside the base, unresolvable, or `realpath` not installed)

**Always pass `allowed_base`.** The default `/` does not mean "any absolute path": with base `/` every path except `/` itself is currently rejected.

**Example:**
```bash
# Validate user input
user_input="../../../etc/passwd"
target="/var/lib/myapp/${user_input}"

if sfu_validate_path "$target" "/var/lib/myapp"; then
    sfu_write_file "$data" "$target"
else
    echo "Invalid path!" >&2
    exit 1
fi
```

### sfu_setup_wd_protection

```bash
sfu_setup_wd_protection
```

Save the current working directory and register `sfu_cleanup_wd_protection` on EXIT. On exit it restores the working directory and removes leftover temp files (see [Secure Temp Directory](#secure-temp-directory)). It also sets and exports `ORIGINAL_PWD` and `SCRIPT_DIR` as read-only variables. Call it once per script: a second call, or a script that has already made either variable read-only, fails with a "readonly variable" error.

**Trap chaining:** An EXIT trap that is already set (your own, or the `LOG_PERFORMANCE` handler of `logging.sh`) is kept: the cleanup runs first, then the existing handler, which still sees the script's real exit status. A raw `trap ... EXIT` set **after** this call replaces the cleanup, so install your own EXIT handler before calling it.

No INT/TERM trap is set: the library does not swallow signals. An untrapped SIGINT or SIGTERM still runs the EXIT trap, so the cleanup fires on signals too.

**Example:**
```bash
trap 'echo "done"' EXIT    # set before: kept, runs after the cleanup
sfu_setup_wd_protection

cd /some/directory
# ... work ...
# Working directory is restored automatically on exit
```

### sfu_cleanup_wd_protection

```bash
sfu_cleanup_wd_protection
```

Manually restore original working directory (usually called by trap).

## Configuration

### Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `STATE_DIRECTORY` | (unset) | systemd StateDirectory path |
| `TMPDIR` | `/tmp` | Custom temp directory |
| `SCRIPT_NAME` | basename of `$0` | Script name for temp file naming |

### Secure Temp Directory

The library creates a secure temp directory:

```
${STATE_DIRECTORY:-${TMPDIR:-/tmp}}/bash-toolkit-secure-${USER}/
```

- Permissions: 700 (owner only), created with `umask 077` scoped to a subshell
- Temp files exist only briefly: they are moved to the target, or removed when an operation fails
- Files left behind by a crash are removed on exit **only if `sfu_setup_wd_protection` was called**: files of the current script (`${SCRIPT_NAME}.*`), and in `/tmp` mode also any file older than 60 minutes. The directory itself is kept

## Common Errors

Errors are printed to stderr as `ERROR [script:function:line]: message`.

| Error Message | Cause | Solution |
|---------------|-------|----------|
| "Content cannot be empty" | First parameter empty | Validate variable before call |
| "Content cannot be empty (heredoc produced no output)" | `sfu_heredoc` got empty input | Check the heredoc or the piped command |
| "Target path cannot be empty" | Target parameter empty | Ensure path variable is set |
| "Target directory 'X' does not exist" | Parent dir missing | `mkdir -p "$(dirname "$file")"` |
| "Failed to append content to target 'X'" | In-place append failed (e.g. disk full) | Check free space and the file |
| "Failed to copy existing file" | Copy-and-replace append could not read the target | Check read permissions |
| "Failed to move temp file to target" | `mv` failed | Check the target and its filesystem |
| "Failed to move temp file (sudo required)" | Target not writable and `sudo mv` failed | Add a sudoers rule or fix permissions |

### Parameter Order Bug

The most common bug is swapping parameters. It usually does not fail with an error: the call succeeds and silently creates a file named after the content in the current directory.

```bash
# WRONG - creates a file named "42" in the current directory
sfu_write_file "$counter_file" "42"

# CORRECT - writes "42" to file
sfu_write_file "42" "$counter_file"
```

**Mnemonic:** "Write the CONTENT to the FILE"

## Examples

### Metric Files (Prometheus)

```bash
#!/bin/bash
source /path/to/secure-file-utils.sh

METRICS_DIR="/var/lib/node_exporter/textfile_collector"

# Write metric atomically (node_exporter requires the trailing newline)
latency=42
sfu_write_file "request_latency_ms ${latency}"$'\n' \
    "${METRICS_DIR}/latency.prom" "644"
```

### State Files

```bash
#!/bin/bash
source /path/to/secure-file-utils.sh

STATE_DIR="${STATE_DIRECTORY:-/var/lib/myapp}"
mkdir -p "$STATE_DIR"

# Track restart count
count_file="${STATE_DIR}/restart_count"
if [[ -f "$count_file" ]]; then
    count=$(<"$count_file")
else
    count=0
fi

((count++))
sfu_write_file "$count" "$count_file"
```

### Configuration Management

```bash
#!/bin/bash
source /path/to/secure-file-utils.sh

# Generate config from template
config="
server:
  port: ${PORT:-8080}
  host: ${HOST:-localhost}
database:
  url: ${DATABASE_URL}
"

# Write atomically with restrictive permissions
sfu_write_file "$config" "/etc/myapp/config.yaml" "640"
```

### Log Rotation Safe Appending

```bash
#!/bin/bash
source /path/to/secure-file-utils.sh

LOG_FILE="/var/log/myapp/events.log"

log_event() {
    local timestamp event
    timestamp=$(date -Iseconds)
    event="$1"
    sfu_append_file "${timestamp} ${event}" "$LOG_FILE"
}

log_event "Application started"
log_event "Processing batch"
log_event "Batch complete"
```

Each call opens the file by path, appends one line and closes it. Since the in-place append keeps the inode, `tail -f` keeps following the file, and logrotate works with both `create` (rename) and `copytruncate`.

### Protecting Against User Input

```bash
#!/bin/bash
source /path/to/secure-file-utils.sh

DATA_DIR="/var/lib/myapp/data"

save_user_file() {
    local filename="$1"
    local content="$2"

    # Validate path before writing
    local target="${DATA_DIR}/${filename}"

    if ! sfu_validate_path "$target" "$DATA_DIR"; then
        echo "ERROR: Invalid filename" >&2
        return 1
    fi

    sfu_write_file "$content" "$target" "644"
}

# Safe: stays in DATA_DIR
save_user_file "report.txt" "Report data"

# Blocked: attempts traversal
save_user_file "../../../etc/passwd" "malicious"
# Returns error, does not write
```

## Integration with systemd

When running under systemd with `StateDirectory=myapp`:

```ini
[Service]
StateDirectory=myapp
```

The library automatically uses `/var/lib/myapp` for temp files:

```bash
# STATE_DIRECTORY is set by systemd
# Temp files go to /var/lib/myapp/bash-toolkit-secure-root/
```

This survives reboots. In StateDirectory mode there is no age-based cleanup; `sfu_cleanup_wd_protection` removes only the current script's leftover temp files.

## Technical Details

### Atomic Write Process

1. Create temp file in secure directory (`mktemp`)
2. Write content to temp file
3. Set permissions (`chmod`)
4. Move temp file to target (`mv` - atomic on POSIX; `sudo mv` if neither the directory nor the target is writable)

Used by `sfu_write_file` and `sfu_heredoc` in write mode.

### Append Process

`sfu_append_file` (and `sfu_append_line`, `sfu_heredoc --append`) chooses one of two paths:

**In place** - the target is not a symlink and is either an existing writable regular file or does not exist in a writable directory:

1. Append `content` plus newline with `>>` (`O_APPEND`) in a subshell with `umask 077`
2. A new file is therefore created 600; an existing file keeps mode, owner and inode

**Copy-and-replace** - symlinks and targets the caller cannot write:

1. Create temp file in secure directory (`mktemp`)
2. Copy the existing target into it (if it is a file), append `content` plus newline
3. Move it to the target with `mv`, or `sudo mv` if the directory is not writable
4. The temp file is removed if any step fails

Copy-and-replace rewrites the whole file and can drop lines that another writer appends between the copy and the move, which is why it is used only where an in-place append is not possible.

### Race Condition Prevention

```
Traditional write:
  [open] → [write partial] → [CRASH] → [partial file remains]

Atomic write:
  [write to temp] → [CRASH] → [original unchanged]
  [write to temp] → [mv atomic] → [complete file or nothing]
```

### umask Handling

The library never changes the caller's umask: there is no file-scope `umask`, so sourcing it leaves the umask of the script and its child processes untouched. `umask 077` is applied only inside subshells, when the secure temp directory is created and when an in-place append creates a new file. Temp files from `mktemp` are 600 anyway, and `sfu_write_file` sets the final mode explicitly with `chmod`.

## See Also

- [ARCHITECTURE.md](../ARCHITECTURE.md) - Dependency information
- [LOGGING.md](LOGGING.md) - Uses secure-file-utils.sh optionally
- [ERROR_HANDLING.md](ERROR_HANDLING.md) - For handling file operation errors
