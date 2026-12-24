# Error Handling Library (v1.1.1)

Domain-specific error handlers for Docker, network, and systemd services with automatic diagnostics and recovery suggestions.

## Quick Start

```bash
#!/bin/bash
set -uo pipefail

source /path/to/foundation/logging.sh
source /path/to/foundation/error-handling.sh

# Stack traces for unexpected errors (opt-in, see "Error Traps")
trap 'error_trap $LINENO "$BASH_COMMAND"' ERR

# Docker error handling
if ! docker start nginx; then
    handle_docker_error "nginx" "Failed to start container"
    exit $ERROR_DOCKER
fi

# Network error handling
if ! sudo ip link set eth1 up; then
    handle_network_error "eth1" "Could not activate interface"
    exit $ERROR_NETWORK
fi
```

## Installation

```bash
# error-handling.sh requires logging.sh
source /path/to/bash-production-toolkit/src/foundation/logging.sh
source /path/to/bash-production-toolkit/src/foundation/error-handling.sh
```

If `logging.sh` is not loaded yet, `error-handling.sh` sources it from its own directory; sourcing fails with `FATAL: logging.sh not found` when it is missing there. An include guard (`_ERROR_HANDLING_LOADED`) makes sourcing the library twice a no-op, so the error counters are not reset.

All log output of the handlers goes through `logging.sh` and therefore to stderr. The `suggest_*_recovery` texts are printed to stdout.

## Error Codes

The library defines standard exit codes for different error domains:

| Constant | Code | Domain |
|----------|------|--------|
| `ERROR_NETWORK` | 10 | Network issues |
| `ERROR_DOCKER` | 20 | Docker container issues |
| `ERROR_FILESYSTEM` | 30 | File system issues |
| `ERROR_PERMISSION` | 40 | Permission denied |
| `ERROR_CONFIG` | 50 | Configuration errors |
| `ERROR_SERVICE` | 60 | systemd service issues |

**Usage:**
```bash
exit $ERROR_DOCKER  # Exit with code 20
```

## API Reference

### Domain Handlers

#### handle_error

```bash
handle_error exit_code "message" [component] [recovery_action]
```

Generic error handler with optional component and recovery. Logs `[component] message (Exit Code: N)` and increments `ERROR_COUNT`.

**Parameters:**
| Parameter | Required | Description |
|-----------|----------|-------------|
| exit_code | Yes | Error code to report |
| message | Yes | Error description |
| component | No | Affected component name (default: `unknown`) |
| recovery_action | No | Name of a defined function to run for recovery |

**Returns:**
- 0: The recovery function ran and returned 0
- exit_code: No recovery function given, the recovery function failed, or `recovery_action` was refused

**Security (CWE-95):** `recovery_action` is never evaluated as a command string. It must be the name of a function defined in the calling shell. Anything else (a command string such as `"cp a b"`, or the name of an undefined function) is refused: the handler logs `Recovery action refused: ...` and returns the original exit code. Since v1.1.0 this is a breaking change for callers that passed command strings.

**Example:**
```bash
restore_default_config() {
    cp config.example config.yaml
}

handle_error 1 "Configuration file missing" "config" restore_default_config
```

#### handle_docker_error

```bash
handle_docker_error "container_name" "error_message"
```

Handle Docker container errors with automatic diagnostics.

**Automatic actions:**
1. Log the error
2. Check container state (`docker inspect`)
3. If `exited`: attempt `docker start` (returns 0 on success)
4. If `running`: run `check_container_health`
5. If `created` (never started, or its start failed): leave it alone and suggest `docker start`
6. If `dead`: remove the container and suggest recovery steps
7. If the container does not exist: suggest recovery steps

Returns `ERROR_DOCKER` (20) unless the restart succeeded.

**Example:**
```bash
if ! docker exec myapp health-check; then
    handle_docker_error "myapp" "Health check failed"
fi
```

#### handle_network_error

```bash
handle_network_error "interface" "error_message"
```

Handle network interface errors with diagnostics.

**Automatic actions:**
1. Log the error
2. Log interface status (`ip link show`)
3. If the status is `DOWN`: attempt `sudo ip link set <interface> up` (returns 0 on success)
4. If the interface does not exist: suggest recovery steps

Returns `ERROR_NETWORK` (10) unless the interface was brought up.

**Example:**
```bash
if ! ping -c 1 gateway.local; then
    handle_network_error "eth0" "Cannot reach gateway"
fi
```

#### handle_service_error

```bash
handle_service_error "service_name" "error_message"
```

Handle systemd service errors with diagnostics.

**Automatic actions:**
1. Log the error
2. If the service is enabled: log its status (`systemctl is-active`)
3. If `failed`: show recent logs (`journalctl -u service --lines=10`), then attempt `sudo systemctl restart`
4. If `inactive`: attempt `sudo systemctl start`
5. If the service is not enabled: suggest recovery steps

Returns 0 if the restart or start succeeded, otherwise `ERROR_SERVICE` (60).

**Example:**
```bash
if ! systemctl is-active nginx; then
    handle_service_error "nginx" "Service not running"
fi
```

### Recovery Suggestions

#### suggest_docker_recovery

```bash
suggest_docker_recovery "container_name"
```

Print Docker recovery commands to stdout.

**Output example (excerpt):**
```
🔧 DOCKER RECOVERY OPTIONS for nginx:

1. Check container logs:
   docker logs nginx --tail=50

2. Recreate compose stack:
   docker-compose down
   docker-compose up -d

3. Update images:
   docker-compose pull
   docker-compose up -d
...
```

#### suggest_network_recovery

```bash
suggest_network_recovery "interface"
```

Print network recovery commands to stdout.

#### suggest_service_recovery

```bash
suggest_service_recovery "service_name"
```

Print systemd service recovery commands to stdout.

### Error Traps

Stack traces are opt-in: sourcing the library installs no trap and changes no shell option. The script decides between two ways to enable them.

#### error_trap

```bash
trap 'error_trap $LINENO "$BASH_COMMAND"' ERR
```

Public ERR trap handler. It logs the failing command, its line and exit code, followed by the call stack (via `caller`). It does not exit; the script continues after the trap ran.

Installed like this, without `set -E`, the trap fires only for failures in the main script body. A failing command inside a function is reported once, at the line where the function was called. This is the recommended form when you only want top-level traces and no change to shell options.

#### set_error_traps

```bash
set_error_traps
```

Installs `error_trap` as ERR trap **and enables errtrace (`set -E`) in the calling shell**. Sourcing the library does not do this; calling the function does. With `set -E` the ERR trap also fires inside functions, command substitutions and subshells.

**Caveats:**
- Any non-zero status outside a condition triggers a trace, including `((i++))` at `i=0` and expected failures inside retry loops
- Commands tested by `if`, `while`, `!`, `&&` or `||` never trigger the trap, with or without `-E`
- `local x=$(cmd)` masks the failure of `cmd` (the status of `local` wins)
- A failing command inside a function is reported twice: at its own line, and again at the call site when the function returns non-zero

If you only want top-level traces, install the trap without `set -E` (see `error_trap` above).

**Example:**
```bash
#!/bin/bash
set -uo pipefail

source /path/to/logging.sh
source /path/to/error-handling.sh
set_error_traps

load_config() {
    cat /etc/myapp/config.yaml
}

load_config
```

**Stack trace output** (stderr, terminal format of `logging.sh`):
```
cat: /etc/myapp/config.yaml: No such file or directory
[14:02:11] [ERROR] Unexpected error at line 9: 'cat /etc/myapp/config.yaml' (Exit Code: 1)
[14:02:11] [ERROR] Call Stack:
[14:02:11] [ERROR]   ./deploy.sh:9 in load_config()
[14:02:11] [ERROR]   ./deploy.sh:12 in main()
[14:02:11] [ERROR] Unexpected error at line 12: 'cat /etc/myapp/config.yaml' (Exit Code: 1)
[14:02:11] [ERROR] Call Stack:
[14:02:11] [ERROR]   ./deploy.sh:12 in main()
```

The second block is the call site of `load_config`, which returned non-zero (see caveats).

### Safe Execution

Both wrappers log `Executing: <description>` before the run and `✅ <description> successful` on success. On failure they call `handle_error` with component `safe_execute`. Nothing is passed through `eval`.

#### safe_execute_cmd

```bash
safe_execute_cmd "description" command [args...]
```

Run a command given as an argument array. The arguments are passed as-is and never re-parsed by the shell, so values with spaces or shell metacharacters are safe.

**Parameters:**
| Parameter | Required | Description |
|-----------|----------|-------------|
| description | Yes | Human-readable description for log output |
| command, args | Yes | Command and its arguments, each as a separate word |

**Returns:**
- 0: Command succeeded
- 2: No command given
- Otherwise: The command's exit code

**Example:**
```bash
safe_execute_cmd "Starting nginx container" docker start nginx
safe_execute_cmd "Copying backup" cp -- "$src_file" "$backup_dir/"
```

#### safe_execute_fn

```bash
safe_execute_fn function_name "description" [recovery_function]
```

Run a named function, with an optional recovery function on failure (handled by `handle_error`, see above).

**Parameters:**
| Parameter | Required | Description |
|-----------|----------|-------------|
| function_name | Yes | Name of a defined function |
| description | No | Human-readable description (default: the function name) |
| recovery_function | No | Name of a defined function to run if the first one fails |

**Returns:**
- 0: Function succeeded
- 2: `function_name` is not a defined function
- Otherwise: The function's exit code, **also when the recovery function succeeded**

**Example:**
```bash
start_nginx()   { docker start nginx; }
restart_nginx() { docker restart nginx; }

safe_execute_fn start_nginx "Starting nginx container" restart_nginx
```

#### safe_execute (deprecated)

```bash
safe_execute function_name ["description"] [recovery_function]
```

**Deprecated since v1.1.0**, use `safe_execute_cmd` or `safe_execute_fn`. Up to v1.0.1 it evaluated its first argument as a command string (CWE-95). It no longer does:

- It always logs a deprecation warning
- A bare name of a defined function is forwarded to `safe_execute_fn` with all arguments
- Any other string is refused with return code 2 and a migration hint:

```
[14:02:11] [WARNING] safe_execute is deprecated, use safe_execute_fn or safe_execute_cmd
[14:02:11] [ERROR] safe_execute: command strings are no longer evaluated: 'docker start nginx'
[14:02:11] [ERROR]   migrate to: safe_execute_cmd "description" cmd arg1 arg2 ...
```

**Migration:**
```bash
# Before (v1.0.1): command string and recovery string, both evaluated
safe_execute "docker start nginx" "Starting nginx container" "docker restart nginx"

# After (v1.1.0): command as argument array ...
safe_execute_cmd "Starting nginx container" docker start nginx

# ... or, when a recovery step is needed, both as functions
start_nginx()   { docker start nginx; }
restart_nginx() { docker restart nginx; }
safe_execute_fn start_nginx "Starting nginx container" restart_nginx
```

The same applies to `handle_error`: a recovery string such as `"cp config.example config.yaml"` becomes a function that runs that command, and its name is passed instead.

### Health Checks

#### check_container_health

```bash
check_container_health "container_name"
```

Log a Docker container's health status (`docker inspect --format '{{.State.Health.Status}}'`):

| Health status | Action |
|---------------|--------|
| `healthy` | Logs info |
| `unhealthy` | Logs a warning, increments `WARNING_COUNT`, prints the health check log |
| `starting` | Logs info |
| none (no health check, or unknown container) | Logs "has no health checks" |

**Returns:** 0 in practice, regardless of the health status. The return code does not reflect health; it is only non-zero if `docker inspect` fails while printing the health log of an unhealthy container. Use it for diagnostics, not as a condition.

**Example:**
```bash
# Diagnostics only
check_container_health "postgres"

# To branch on health, query Docker directly
if [[ "$(docker inspect --format '{{.State.Health.Status}}' postgres 2>/dev/null)" == "healthy" ]]; then
    echo "Database is ready"
else
    handle_docker_error "postgres" "Database not healthy"
fi
```

### Recovery Mode

#### enable_recovery_mode

```bash
enable_recovery_mode
```

Sets `RECOVERY_MODE=true` and logs "Recovery mode enabled". No function of the library reads this flag: the domain handlers attempt their recovery steps (restart, start, bring interface up) whether or not recovery mode is enabled. The flag is available for your own scripts:

```bash
enable_recovery_mode

if [[ "$RECOVERY_MODE" == "true" ]]; then
    restore_default_config
fi
```

### Statistics

#### cleanup_and_exit

```bash
cleanup_and_exit [exit_code]
```

Print an error/warning summary (only if `ERROR_COUNT` or `WARNING_COUNT` is non-zero) and exit with `exit_code` (default: 0).

The default is 0 even if errors were counted, because a counted error can have been recovered.
Pass the exit code if a failure has to reach cron or CI.

**Example:**
```bash
# At end of script
cleanup_and_exit $?
```

**Output** (stderr, preceded by an empty line on stdout):
```
[14:02:11] [INFO] === ERROR HANDLING SUMMARY ===
[14:02:11] [INFO] Errors: 2
[14:02:11] [INFO] Warnings: 1
```

## Global Counters

The library tracks error statistics:

| Variable | Description |
|----------|-------------|
| `ERROR_COUNT` | Errors handled by `handle_error` and the domain handlers |
| `WARNING_COUNT` | Warnings counted by the library (unhealthy containers in `check_container_health`) |
| `RECOVERY_MODE` | Set by `enable_recovery_mode`; not read by the library (see above) |

```bash
# Check error count
if [[ $ERROR_COUNT -gt 0 ]]; then
    echo "Script had $ERROR_COUNT errors"
fi
```

## Examples

### Docker Deployment Script

```bash
#!/bin/bash
set -uo pipefail

source /path/to/logging.sh
source /path/to/error-handling.sh

set_error_traps

deploy_container() {
    local container="$1"
    local image="$2"
    local previous=""

    log_info "Deploying ${container}"

    if ! docker pull "$image"; then
        handle_error "$ERROR_DOCKER" "Failed to pull ${image}" "$container"
        return
    fi

    # The name must be free for the new container. The old one stays under
    # another name until the new one runs
    if docker container inspect "$container" >/dev/null 2>&1; then
        previous="${container}-previous"
        docker rm -f "$previous" >/dev/null 2>&1   # left over from an aborted run
        if ! docker stop "$container" || ! docker rename "$container" "$previous"; then
            handle_error "$ERROR_DOCKER" "Failed to stop the old container" "$container"
            return
        fi
    fi

    if ! docker run -d --name "$container" "$image"; then
        docker rm -f "$container" >/dev/null 2>&1
        if [[ -n "$previous" ]]; then
            docker rename "$previous" "$container" && docker start "$container"
        fi
        handle_error "$ERROR_DOCKER" "Failed to start ${image}, old container restored" "$container"
        return
    fi

    [[ -z "$previous" ]] || docker rm "$previous"
    log_notice "Deployed ${container}"
}

failed=0
deploy_container "web" "nginx:latest" || failed=1
deploy_container "api" "myapp:latest" || failed=1

cleanup_and_exit "$failed"
```

`handle_docker_error` does not fit here: it starts an exited container, which would bring the
old image back and report success.

### Network Health Monitor

```bash
#!/bin/bash
set -uo pipefail

source /path/to/logging.sh
source /path/to/error-handling.sh

check_interface() {
    local iface="$1"
    local gateway="$2"

    if ! ip link show "$iface" | grep -q "state UP"; then
        handle_network_error "$iface" "Interface is DOWN"
        return $ERROR_NETWORK
    fi

    if ! ping -c 1 -W 2 "$gateway" >/dev/null 2>&1; then
        handle_network_error "$iface" "Cannot reach gateway ${gateway}"
        return $ERROR_NETWORK
    fi

    log_info "Interface ${iface} is healthy"
}

check_interface "eth0" "192.168.1.1"
check_interface "eth1" "10.0.0.1"
```

### systemd Service Checker

```bash
#!/bin/bash
set -uo pipefail

source /path/to/logging.sh
source /path/to/error-handling.sh

REQUIRED_SERVICES=(
    "nginx"
    "postgresql"
    "redis"
)

for service in "${REQUIRED_SERVICES[@]}"; do
    if ! systemctl is-active --quiet "$service"; then
        handle_service_error "$service" "Service not running"
    else
        log_info "Service ${service} is running"
    fi
done

if [[ $ERROR_COUNT -gt 0 ]]; then
    log_error "Health check failed: ${ERROR_COUNT} services down"
    exit 1
fi

log_success "All services healthy"
```

### Custom Error Handler

```bash
#!/bin/bash
source /path/to/logging.sh
source /path/to/error-handling.sh

# Custom handler for database errors
handle_database_error() {
    local db="$1"
    local message="$2"

    log_error "[DATABASE] ${message}"
    log_error "Database: ${db}"

    # Custom diagnostics
    if command -v psql >/dev/null; then
        log_info "Checking PostgreSQL status..."
        pg_isready -h localhost || true
    fi

    # Count and log the error via the generic handler
    handle_error 50 "$message" "database"
}

# Usage
if ! psql -c "SELECT 1" >/dev/null 2>&1; then
    handle_database_error "main" "Database connection failed"
    exit $ERROR_CONFIG
fi
```

## Integration with Alerting

Combine with [alerts.sh](../monitoring/ALERTS.md) for notifications:

```bash
#!/bin/bash
source /path/to/logging.sh
source /path/to/error-handling.sh
source /path/to/monitoring/alerts.sh

export ALERT_WEBHOOK_URL="https://your-webhook-endpoint/TOKEN"

if ! docker start nginx; then
    handle_docker_error "nginx" "Container failed to start"
    send_alert "DOCKER_ERROR" "nginx container failed to start"
    exit $ERROR_DOCKER
fi
```

## See Also

- [ARCHITECTURE.md](../ARCHITECTURE.md) - Error handling philosophy
- [LOGGING.md](LOGGING.md) - Required dependency
- [ALERTS.md](../monitoring/ALERTS.md) - For alerting on errors
