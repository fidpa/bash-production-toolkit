# Alerts Library (v2.2.0)

Generic webhook alerting with rate limiting, severity auto-derivation, and recovery notifications.
Works with any Slack-compatible webhook: Mattermost, Slack, Discord, or custom endpoints.

## Quick Start

```bash
#!/bin/bash
set -uo pipefail

source /path/to/monitoring/alerts.sh

export ALERT_WEBHOOK_URL="https://mattermost.example.com/hooks/TOKEN"
export ALERTS_PREFIX="[MyApp]"

# Send rate-limited alert (severity auto-derived from type name)
send_alert "BACKUP_FAILED" "Backup failed: disk full"
# → emoji: 🟠, severity: error (from *_FAILED pattern)

# Send recovery notification
send_alert "SERVICE_RECOVERED" "nginx is back online"
# → emoji: 🔵, severity: notice (from *_RECOVERED pattern)
```

## Installation

```bash
source /path/to/bash-production-toolkit/src/monitoring/alerts.sh
```

## Migration from v1.x

```bash
# Before (v1.x — Telegram)
export TELEGRAM_BOT_TOKEN="123:abc"
export TELEGRAM_CHAT_ID="-1234"
export TELEGRAM_PREFIX="[MyApp]"
send_telegram_alert "backup_failed" "Disk full" "❌"

# After (v2.0.0 — Generic Webhook)
export ALERT_WEBHOOK_URL="https://your-webhook-endpoint/TOKEN"
export ALERTS_PREFIX="[MyApp]"
send_alert "BACKUP_FAILED" "Disk full"
# emoji and severity auto-derived from type name
```

## Configuration

### Required Environment Variables

| Variable | Description |
|----------|-------------|
| `ALERT_WEBHOOK_URL` | Slack-compatible webhook endpoint URL |

### Optional Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `ALERT_WEBHOOK_CACERT` | `<not set>` | Path to CA cert for self-signed TLS |
| `ALERTS_PREFIX` | `[System]` | Prefix for all messages |
| `RATE_LIMIT_SECONDS` | `1800` | Cooldown between identical alerts (30 min) |
| `STATE_DIR` | `/var/lib/alerts` | Directory for state files. Under systemd the default is the unit's `StateDirectory=` (the first one of several) |
| `ENABLE_RECOVERY_ALERTS` | `true` | Send recovery notifications |

### Supported Webhook Endpoints

The library sends Slack-compatible JSON `{"text": "..."}` payloads:

| Service | URL Format |
|---------|-----------|
| **Mattermost** | `https://your-mm.example.com/hooks/TOKEN` |
| **Slack** | `https://hooks.slack.com/services/T/B/TOKEN` |
| **Discord** | `https://discord.com/api/webhooks/ID/TOKEN/slack` |
| **Custom** | Any endpoint accepting `{"text": "..."}` |

Discord shows the URL without `/slack`. Append it: the plain URL rejects this format with HTTP 400.

## API Reference

### send_alert

```bash
send_alert "ALERT_TYPE" "message" [emoji] [prefix] [rate_key]
```

Send a rate-limited webhook alert. Severity and emoji are auto-derived from the alert type name.

**Parameters:**
| Parameter | Required | Default | Description |
|-----------|----------|---------|-------------|
| ALERT_TYPE | Yes | - | Unique identifier (UPPER_SNAKE_CASE recommended) |
| message | Yes | - | Alert message text |
| emoji | No | (auto) | Override emoji (disables auto-derivation) |
| prefix | No | `$ALERTS_PREFIX` | Override message prefix |
| rate_key | No | ALERT_TYPE | Name of the cooldown this alert counts towards |

**Severity Auto-Derivation:**

| Pattern | Severity | Emoji | Example Types |
|---------|----------|-------|---------------|
| `*_CRITICAL`, `*_DOWN` | critical | 🔴 | `SERVICE_DOWN`, `DB_CRITICAL` |
| `*_FAILED`, `*_ERROR`, `*_FAILURE` | error | 🟠 | `BACKUP_FAILED`, `DISK_ERROR` |
| `*_WARNING`, `*_DEGRADED`, `*_HIGH` | warning | 🟡 | `CPU_HIGH`, `DISK_DEGRADED` |
| `*_RECOVERED`, `*_RESOLVED`, `*_SUCCESS` | notice | 🔵 | `SERVICE_RECOVERED`, `DISK_RESOLVED` |
| everything else | info | ⚪ | `SYSTEM_BOOT`, `TASK_NEW` |

**Rate Limiting:**
- Each `ALERT_TYPE` has an independent cooldown
- Default: 30 minutes between identical alerts
- Customize via `RATE_LIMIT_SECONDS`
- If several instances share one `ALERT_TYPE`, give each its own `rate_key`. Otherwise the
  first one silences the others for `RATE_LIMIT_SECONDS`
- Without a writable `STATE_DIR` there is no rate limit: every call sends, and an error is
  logged each time
- Only a delivered alert uses up the cooldown: if delivery fails (including a missing
  `ALERT_WEBHOOK_URL`), no timestamp is left behind and the next call for the same
  `ALERT_TYPE` tries again instead of staying silent for `RATE_LIMIT_SECONDS`

**Delivery:**
- Success is judged by the HTTP status: only a `2xx` response counts as delivered.
  curl's exit code is not used, because curl exits 0 on HTTP 4xx/5xx as well — a
  webhook that rejects the message (revoked token, deleted channel) is a failure
- curl retries transient errors (timeouts, HTTP 408, 429, 500, 502, 503, 504) up to
  3 times, 2 seconds apart or as long as the server asks for with `Retry-After`; the final
  status decides. An attempt takes 10 seconds at most and no retry starts after 30 seconds,
  so a call returns after 40 seconds at the latest
- The URL, which contains the token, and the message are passed to curl on file descriptors.
  Arguments would be visible to every local user in the process list
- A failure is logged with its cause: `Webhook delivery failed: HTTP <code>`, or
  `Webhook delivery failed: no HTTP response (DNS, TLS or timeout)` when no HTTP
  response arrived at all (this also covers a refused connection)

**Returns:**
- 0: Alert delivered (HTTP 2xx) or rate-limited (success)
- 1: Error — missing `ALERT_WEBHOOK_URL`, no HTTP response, or any non-2xx HTTP status

`ALERT_OUTCOME` tells the two successes apart. After the call it is `sent`, `suppressed`
(rate-limited) or `failed`. It is a shell variable, so it is lost if `send_alert` runs in
`$(...)` or in the background.

```bash
send_alert "SERVICE_DOWN" "nginx is down" "" "" "SERVICE_DOWN_nginx"
if [[ "$ALERT_OUTCOME" == "suppressed" ]]; then
    log_info "Already reported within the last ${RATE_LIMIT_SECONDS}s"
fi
```

**Examples:**
```bash
# Severity auto-derived from type name
send_alert "BACKUP_FAILED" "Backup failed at 03:00"       # 🟠 error
send_alert "SERVICE_DOWN" "nginx not responding"           # 🔴 critical
send_alert "DISK_HIGH" "Disk usage at 85%"                # 🟡 warning
send_alert "SERVICE_RECOVERED" "nginx is back online"     # 🔵 notice
send_alert "SYSTEM_BOOT" "Server rebooted"                # ⚪ info

# Custom emoji (overrides auto-derivation)
send_alert "BACKUP_FAILED" "Backup failed" "🚨"

# Custom prefix per alert
send_alert "DEPLOY_COMPLETE" "v2.0 deployed" "" "[Deployment]"

# Suppress prefix (empty string)
send_alert "HEARTBEAT" "All systems nominal" "💚" ""
```

### send_recovery_alert

```bash
send_recovery_alert "alert_type" "identifier" [message]
```

Send a recovery notification for `alert_type`+`identifier` and remove its marker file.
It only sends if the marker file `${STATE_DIR}/.smart_<alert_type>_<identifier>` exists.

> **The caller must create the marker.** Nothing in the toolkit writes this file —
> neither `send_alert` nor smart-alerts.sh (which keeps its own state under
> `SMART_ALERT_STATE_DIR`). Without it, `send_recovery_alert` returns 0 and sends
> nothing. Create the marker yourself once the problem has been alerted (see the
> example below). Both parts of the name are sanitized: every character outside
> `a-zA-Z0-9_.-` is removed, so the marker must use the sanitized form.

**Parameters:**
| Parameter | Required | Default | Description |
|-----------|----------|---------|-------------|
| alert_type | Yes | - | Alert category |
| identifier | Yes | - | Instance identifier |
| message | No | "Recovered" | Recovery message |

**Behavior:**
- No marker file: does nothing, returns 0
- Marker file present: removes it, then calls
  `send_alert "<alert_type>_RECOVERED" "<message>" "✅" "[Recovery]"` (notice severity,
  fixed ✅ emoji and `[Recovery]` prefix) and returns its result
- The marker is removed before sending, so a failed delivery is not retried by the
  next call
- The recovery goes through `send_alert`'s rate limit with the key
  `<alert_type>_RECOVERED_<identifier>`, so each identifier has its own cooldown
- `ENABLE_RECOVERY_ALERTS=false`: returns 0 without sending and leaves the marker in place

**Example:**
```bash
marker="${STATE_DIR}/.smart_service_down_nginx"

if systemctl is-active --quiet nginx; then
    send_recovery_alert "service_down" "nginx" "nginx is back online"
elif send_alert "NGINX_DOWN" "nginx is not running"; then
    # Alert delivered (or still in its cooldown): arm the recovery notification
    touch "$marker"
fi
```

For grace periods and downtime-aware recovery without managing marker files, use
`sa_register_event`/`sa_register_recovery` from [smart-alerts.sh](SMART_ALERTS.md).

### clear_rate_limit

```bash
clear_rate_limit "alert_type"
```

Clear rate limit for an alert type, or for a `rate_key` if one was given (useful for testing
or manual reset).

**Example:**
```bash
clear_rate_limit "BACKUP_FAILED"
send_alert "BACKUP_FAILED" "Testing alert delivery"
```

## State Files

The library stores state in `STATE_DIR`:

```
$STATE_DIR/
├── .last_alert_BACKUP_FAILED      # Timestamp of last alert (rate limiting)
├── .last_alert_SERVICE_DOWN       # Per alert type or rate_key
└── .smart_service_down_nginx      # Recovery marker - created by the caller, not the library
```

Characters other than letters, digits, `_`, `.` and `-` are dropped from the name, and a checksum
is added so that `DISK_/var` and `DISK_var` stay apart.

`.last_alert_*` files are written by `send_alert` and removed again when the delivery
fails. `.smart_*` markers are only read and removed by `send_recovery_alert`; see
[send_recovery_alert](#send_recovery_alert).

## Examples

### Monitoring Script

```bash
#!/bin/bash
set -uo pipefail

source /path/to/monitoring/alerts.sh

export ALERT_WEBHOOK_URL="${ALERT_WEBHOOK_URL}"
export ALERTS_PREFIX="[Monitor]"
export RATE_LIMIT_SECONDS=3600  # 1 hour

# CPU check
cpu=$(top -bn1 | grep "Cpu(s)" | awk '{print int($2)}')
if [[ $cpu -gt 90 ]]; then
    send_alert "CPU_HIGH" "CPU usage: ${cpu}%"
fi

# Disk check
disk=$(df / | awk 'NR==2 {print int($5)}')
if [[ $disk -gt 80 ]]; then
    send_alert "DISK_HIGH" "Root disk usage: ${disk}%"
fi
```

### Service Health Checker

```bash
#!/bin/bash
set -uo pipefail

source /path/to/monitoring/alerts.sh

SERVICES=("nginx" "postgresql" "redis")

for service in "${SERVICES[@]}"; do
    if systemctl is-active --quiet "$service"; then
        send_recovery_alert "service_down" "$service" "${service} is running"
    elif send_alert "${service^^}_DOWN" "${service} is not running"; then
        # Arm the recovery notification (send_recovery_alert needs this marker)
        touch "${STATE_DIR}/.smart_service_down_${service}"
    fi
done
```

### Backup Notifications

```bash
#!/bin/bash
set -uo pipefail

source /path/to/foundation/logging.sh
source /path/to/monitoring/alerts.sh

export ALERT_WEBHOOK_URL="${ALERT_WEBHOOK_URL}"
export ALERTS_PREFIX="[Backup]"

if restic backup /data; then
    send_alert "BACKUP_SUCCESS" "Daily backup completed successfully"
else
    send_alert "BACKUP_FAILED" "Daily backup failed - check logs"
fi
```

### Self-Signed TLS (e.g., step-ca)

```bash
#!/bin/bash
set -uo pipefail

source /path/to/monitoring/alerts.sh

export ALERT_WEBHOOK_URL="https://mattermost.internal/hooks/TOKEN"
export ALERT_WEBHOOK_CACERT="/usr/local/share/ca-certificates/step-ca.crt"

send_alert "SYSTEM_BOOT" "Server restarted"
```

## Rate Limiting

### Per-Alert-Type Limiting

Each alert type has an independent cooldown:

```bash
export RATE_LIMIT_SECONDS=1800

send_alert "CPU_HIGH" "..."    # Sent
send_alert "CPU_HIGH" "..."    # Rate-limited for 30 min
send_alert "DISK_HIGH" "..."   # Sent (different type)
```

### Failed Deliveries

A failed delivery does not start the cooldown:

```bash
send_alert "BACKUP_FAILED" "..."   # Webhook answers HTTP 503 → returns 1, no timestamp kept
send_alert "BACKUP_FAILED" "..."   # Next call tries again (not rate-limited)
```

### Inline Override

```bash
# Critical alerts: shorter cooldown
RATE_LIMIT_SECONDS=300 send_alert "SERVICE_DOWN" "..."

# Low-priority: longer cooldown
RATE_LIMIT_SECONDS=7200 send_alert "HEALTH_CHECK" "All OK"
```

## See Also

- [SMART_ALERTS.md](SMART_ALERTS.md) - Grace periods, event aggregation, state machine
- [ARCHITECTURE.md](../ARCHITECTURE.md) - Dependency information
- [ERROR_HANDLING.md](../foundation/ERROR_HANDLING.md) - For alerting on errors
