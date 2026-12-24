# Smart Alerts Library (v2.3.0)

Advanced event tracking with grace periods and intelligent recovery detection. Prevents alert fatigue from transient issues.
Uses `send_alert()` from alerts.sh v2.2.0 (webhook-generic, no Telegram dependency).

## Quick Start

```bash
#!/bin/bash
set -uo pipefail

source /path/to/monitoring/alerts.sh
source /path/to/monitoring/smart-alerts.sh

export ALERT_WEBHOOK_URL="https://mattermost.example.com/hooks/TOKEN"

# Initialize state directories
sa_init

# Register event (starts grace period)
sa_register_event "wan_down" "primary" "Primary WAN is unreachable"

# In monitoring loop - check if grace period exceeded
sa_check_pending_alerts

# In the same loop - drop events that went quiet without a recovery
sa_cleanup_old_events

# When issue resolves
sa_register_recovery "wan_down" "primary" "Primary WAN restored"
```

Call `sa_check_pending_alerts` and `sa_cleanup_old_events` regularly — every loop
iteration or every run of a timer/cron job. Without the cleanup, an event that was
alerted but never passed to `sa_register_recovery` stays in its state file forever,
and every later occurrence of it stays silent.

## Why Smart Alerts?

Standard alerting leads to **alert fatigue**:

```
12:00:00 - WAN down alert
12:00:30 - WAN recovered
12:01:00 - WAN down alert
12:01:45 - WAN recovered
12:02:00 - WAN down alert
...
```

Smart alerts solve this with **grace periods**:

```
12:00:00 - Event registered, grace period starts (180s)
12:00:30 - Event clears, grace period cancelled (no alert)
12:02:00 - Event registered, grace period starts
12:05:00 - Grace period exceeded → ALERT SENT
12:10:00 - Issue persists for 5+ min → RECOVERY ALERT when resolved
```

## Installation

```bash
# smart-alerts.sh requires alerts.sh
source /path/to/bash-production-toolkit/src/monitoring/alerts.sh
source /path/to/bash-production-toolkit/src/monitoring/smart-alerts.sh
```

**External dependency:** `jq` (for JSON state management)

## Configuration

### Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `SMART_ALERT_ENABLED` | `true` | Enable/disable smart alerts |
| `SMART_ALERT_GRACE_PERIOD` | `180` | Seconds before first alert (3 min) |
| `SMART_ALERT_RECOVERY_THRESHOLD` | `300` | Min downtime for recovery alert (5 min) |
| `SMART_ALERT_AGGREGATION_WINDOW` | `300` | Event aggregation window (5 min) - reserved for future use, currently has no effect |
| `SMART_ALERT_QUIET_PERIOD` | `3600` | Seconds without a new `sa_register_event` after which `sa_cleanup_old_events` drops an event (1 h) |
| `SMART_ALERT_RETRY_INTERVAL` | `300` | Seconds between two attempts to deliver the same alert (5 min) |
| `SMART_ALERT_STATE_DIR` | see below | State file directory |

All values are read once when the library is sourced; set them before `source`.

Without `SMART_ALERT_STATE_DIR` the state is in `smart-alerts/` below the unit's `StateDirectory=`
under systemd, and in `/var/lib/smart-alerts` otherwise.

### Configuration Examples

```bash
# Quick detection (30s grace, 1 min recovery threshold)
export SMART_ALERT_GRACE_PERIOD=30
export SMART_ALERT_RECOVERY_THRESHOLD=60

# Conservative (5 min grace, 10 min recovery)
export SMART_ALERT_GRACE_PERIOD=300
export SMART_ALERT_RECOVERY_THRESHOLD=600

# Disable smart alerts (use standard alerting)
export SMART_ALERT_ENABLED=false
```

## API Reference

### sa_init

```bash
sa_init
```

Initialize state directories. Call once at script start.

**Creates:**
```
$SMART_ALERT_STATE_DIR/
├── events/     # Event state files (JSON)
└── pending/    # Pending event markers
```

An event is stored as `<event_type>_<identifier>.json`, without characters other than letters,
digits, `_`, `.` and `-`. If another event already has that name (`/var` and `var`), a checksum is
added: `<event_type>_<identifier>~<checksum>.json`.

**Returns:** 0 if events can be recorded, 1 with a logged error if the directory cannot be
created or written. The other functions call `sa_init` themselves.

### sa_register_event

```bash
sa_register_event "event_type" "identifier" "message" [details]
```

Register an event occurrence.

**Parameters:**
| Parameter | Required | Description |
|-----------|----------|-------------|
| event_type | Yes | Event category (e.g., "wan_down") |
| identifier | Yes | Unique instance (e.g., "primary") |
| message | Yes | Alert message |
| details | No | Additional context |

**Behavior:**
1. First occurrence: Creates pending event, starts grace period
2. Repeated: Updates `last_seen` timestamp (no new alert, no new grace period)
3. Critical event: Sends the alert immediately (no grace period) and marks the event as
   alerted. If the alert is not delivered, the event stays pending and is sent again by a
   later registration, at the earliest after `SMART_ALERT_RETRY_INTERVAL`

**Returns:**
- 0: the event was recorded, for pending, repeated and critical events alike. The return
  value does not tell whether an alert was sent: a failed delivery of a critical alert
  is logged, not returned.
- 1: the event could not be recorded, usually because `SMART_ALERT_STATE_DIR` is not
  writable. The error log contains the message of the lost event. A critical event is sent
  anyway, on every registration.

**Example:**
```bash
# Standard event with grace period
sa_register_event "disk_full" "root" "Root disk at 95%"

# With details
sa_register_event "service_down" "nginx" "nginx stopped unexpectedly" \
    "Exit code: 137, Signal: SIGKILL"
```

### sa_check_pending_alerts

```bash
sa_check_pending_alerts
```

Process pending events and send alerts for exceeded grace periods.

**Call this periodically** (e.g., every 30 seconds in monitoring loop).

**Behavior:**
1. Scans pending events
2. If grace period exceeded (measured from `first_seen`): sends the alert via `send_alert`
   and marks the event as "alerted". The severity comes from the event type
   (`SERVICE_DOWN` is critical), the cooldown counts per event type and identifier
   (`rate_key` `<event_type>_<identifier>`)
3. If the delivery fails or the rate limit suppresses the alert, the event stays pending.
   A call after `SMART_ALERT_RETRY_INTERVAL` tries again. The failure is logged, not returned
4. Critical events whose delivery failed are retried without waiting for the grace period

While the webhook is unreachable, one attempt can block the loop for up to 40 seconds:
alerts.sh allows 10 seconds per request and starts retries for 30 seconds.
`SMART_ALERT_RETRY_INTERVAL` keeps this from happening on every call.

An event file that cannot be read, for example an empty one after a full disk, is skipped with a
logged error. The next `sa_register_event` for that event replaces it.

**Returns:** 0, or 1 if the event state cannot be read or written.

**Example:**
```bash
# Monitoring loop
while true; do
    check_services

    # Process any pending alerts, then drop events that went quiet
    sa_check_pending_alerts
    sa_cleanup_old_events

    sleep 30
done
```

### sa_register_recovery

```bash
sa_register_recovery "event_type" "identifier" [message]
```

Register that an event has recovered.

**Parameters:**
| Parameter | Required | Default | Description |
|-----------|----------|---------|-------------|
| event_type | Yes | - | Event category |
| identifier | Yes | - | Instance identifier |
| message | No | "Recovered" | Recovery message |

**Behavior:**
1. No state file for this event: Nothing happens
2. Event never alerted, or downtime (since `first_seen`) < `SMART_ALERT_RECOVERY_THRESHOLD`:
   Clear silently
3. Event alerted and downtime >= threshold: Send recovery alert, then clear. A recovery
   message that cannot be delivered is logged, not repeated

**Returns:** 0, or 1 if the state file cannot be removed.

**Example:**
```bash
if ping -c 1 gateway.local >/dev/null 2>&1; then
    sa_register_recovery "wan_down" "primary" "Connection restored"
else
    sa_register_event "wan_down" "primary" "Cannot reach gateway"
fi
```

### sa_cleanup_old_events

```bash
sa_cleanup_old_events [max_quiet_seconds]
```

Drop events that have not been registered for longer than the quiet period.

**Parameters:**
| Parameter | Required | Default | Description |
|-----------|----------|---------|-------------|
| max_quiet_seconds | No | `$SMART_ALERT_QUIET_PERIOD` (3600) | Quiet time after which an event is dropped |

**Call this periodically**, e.g. next to `sa_check_pending_alerts`.

**Behavior:**
1. Scans all events, pending and alerted
2. Quiet time is measured from `last_seen` inside the state file (not the file's mtime)
3. Alerted events quiet for `max_quiet_seconds` or longer are deleted — **without** a
   recovery message
4. An event whose alert was not delivered yet stays, so that it still arrives after a longer
   webhook outage. After 7 quiet days it is deleted, with an error in the log
5. A state file that cannot be read or has no valid timestamp counts as old and is
   deleted as well
6. An event that keeps being registered keeps a fresh `last_seen` and stays; it is not
   re-alerted
7. Does nothing when `SMART_ALERT_ENABLED=false`

Why it is needed: an event that was alerted but never passed to `sa_register_recovery`
(the check that would report the recovery was removed, renamed or never written) would
otherwise keep its state file forever. Every later occurrence of the same
`event_type`/`identifier` only refreshes `last_seen` and never alerts again. Once the
cleanup has dropped it, the next occurrence starts a new grace period and alerts again.

Choose a quiet period well above the interval in which your checks re-register an
ongoing event; `0` drops every alerted event.

**Returns:**
- 0: Success (also when nothing was dropped)
- 1: `max_quiet_seconds` is not a non-negative integer, or the state directory is not writable

**Example:**
```bash
# Default quiet period (SMART_ALERT_QUIET_PERIOD, 1 hour)
sa_cleanup_old_events

# Explicit: drop events not seen for 2 hours
sa_cleanup_old_events 7200
```

## Critical Events

Certain events bypass the grace period and alert immediately:

| Event Type | Description |
|------------|-------------|
| `BOTH_WANS_DOWN` | Complete network outage |
| `SELF_HEALING_FAILED` | Auto-recovery mechanism failed |
| `CRITICAL_SERVICE_DOWN` | Essential service failed |

**Example:**
```bash
# This alerts immediately (no grace period)
sa_register_event "BOTH_WANS_DOWN" "network" "All WAN connections lost"
```

## One-Shot Scripts

The grace period is only evaluated by `sa_check_pending_alerts`, and only once
`SMART_ALERT_GRACE_PERIOD` has passed since the first registration. A script that runs
once, calls `sa_register_event` and exits never reaches the end of the grace period:
the event stays pending and no alert is sent.

- **Recurring checks** (timer, cron, loop): fine — the state files persist between
  runs, so call `sa_register_event`, `sa_check_pending_alerts` and
  `sa_cleanup_old_events` on every run; a later run sends the alert.
- **One-shot scripts** (a backup job, a deploy hook): use a critical event type, which
  alerts immediately, or call `send_alert` from alerts.sh directly.

```bash
# One-shot backup job: no later run would ever process a grace period
if ! restic backup /data; then
    send_alert "BACKUP_FAILED" "Nightly backup failed"
fi
```

## Event State Machine

```
            register_event()                 register_event()
            (normal type)                    (critical type)
                  │                                │
                  ▼                                │
            ┌─────────────┐                        │
            │   PENDING   │                        │
            └─────────────┘                        │
              │         │                          │
  register_recovery()   grace period exceeded      │
  before grace          (check_pending_alerts)     │
              │         │                          │
              │         ▼                          │
              │   ┌─────────────┐                  │
              │   │   ALERTED   │◄─────────────────┘
              │   └─────────────┘
              │         │
              │   register_recovery()
              │   (recovery alert if downtime >= threshold)
              │         │
              ▼         ▼
            ┌─────────────────────┐
            │  DROPPED            │   state file deleted;
            │                     │   next register_event()
            │                     │   starts again at PENDING
            └─────────────────────┘
                      ▲
                      │
        quiet longer than SMART_ALERT_QUIET_PERIOD
        (cleanup_old_events, from ALERTED; from PENDING
         only after 7 days; no recovery message)
```

The step to `ALERTED` requires a successful delivery. Until then the event is `PENDING`,
critical types included. If it recovers before that, it is cleared silently.

`DROPPED` is not stored: the state file is simply removed. Only `pending` and
`alerted` appear in the `status` field.

## State File Format

Events are stored as JSON:

```json
{
    "event_type": "wan_down",
    "identifier": "primary",
    "message": "Primary WAN is unreachable",
    "details": "Gateway 192.168.1.1 not responding",
    "first_seen": 1704067200,
    "last_seen": 1704067500,
    "alert_sent": false,
    "status": "pending"
}
```

After an attempt that did not deliver the alert, `last_attempt` holds its time.

## Examples

### Network Monitoring

```bash
#!/bin/bash
set -uo pipefail

# Set SMART_ALERT_* before sourcing (read once at source time)
export SMART_ALERT_GRACE_PERIOD=180
export SMART_ALERT_RECOVERY_THRESHOLD=300

source /path/to/monitoring/alerts.sh
source /path/to/monitoring/smart-alerts.sh

sa_init

check_wan() {
    local name="$1"
    local gateway="$2"

    if ping -c 1 -W 2 "$gateway" >/dev/null 2>&1; then
        sa_register_recovery "wan_down" "$name" "${name} WAN restored"
    else
        sa_register_event "wan_down" "$name" "${name} WAN unreachable" \
            "Gateway: ${gateway}"
    fi
}

while true; do
    check_wan "primary" "192.168.1.1"
    check_wan "backup" "10.0.0.1"

    # Process pending alerts, drop events that went quiet
    sa_check_pending_alerts
    sa_cleanup_old_events

    sleep 30
done
```

### Service Health Monitor

```bash
#!/bin/bash
set -uo pipefail

source /path/to/monitoring/alerts.sh
source /path/to/monitoring/smart-alerts.sh

sa_init

SERVICES=("nginx" "postgresql" "redis")

check_services() {
    for service in "${SERVICES[@]}"; do
        if systemctl is-active --quiet "$service"; then
            sa_register_recovery "service_down" "$service" \
                "${service} is running"
        else
            sa_register_event "service_down" "$service" \
                "${service} is DOWN" \
                "$(systemctl status "$service" 2>&1 | head -5)"
        fi
    done
}

while true; do
    check_services
    sa_check_pending_alerts
    sa_cleanup_old_events
    sleep 60
done
```

### Disk Space Monitor with Thresholds

```bash
#!/bin/bash
set -uo pipefail

# Set SMART_ALERT_* before sourcing (read once at source time)
# Short grace period for disk issues
export SMART_ALERT_GRACE_PERIOD=60

source /path/to/monitoring/alerts.sh
source /path/to/monitoring/smart-alerts.sh

sa_init

check_disk() {
    local mount="$1"
    local warn_threshold="$2"
    local crit_threshold="$3"

    local usage
    usage=$(df "$mount" | awk 'NR==2 {print int($5)}')

    if [[ $usage -ge $crit_threshold ]]; then
        # Critical: immediate alert (bypass grace period)
        sa_register_event "CRITICAL_SERVICE_DOWN" "disk_${mount}" \
            "CRITICAL: ${mount} at ${usage}%"
        return
    fi
    # Each event type needs its own recovery, otherwise it counts as reported
    # and does not alert again
    sa_register_recovery "CRITICAL_SERVICE_DOWN" "disk_${mount}" \
        "${mount} below ${crit_threshold}%: ${usage}%"

    if [[ $usage -ge $warn_threshold ]]; then
        sa_register_event "disk_warning" "disk_${mount}" \
            "Warning: ${mount} at ${usage}%"
    else
        sa_register_recovery "disk_warning" "disk_${mount}" \
            "${mount} back to ${usage}%"
    fi
}

while true; do
    check_disk "/" 80 95
    check_disk "/var" 80 95
    check_disk "/data" 70 90

    sa_check_pending_alerts
    sa_cleanup_old_events
    sleep 120
done
```

### Container Health with Grace Periods

```bash
#!/bin/bash
set -uo pipefail

# Set SMART_ALERT_* before sourcing (read once at source time)
# Containers may restart legitimately - longer grace
export SMART_ALERT_GRACE_PERIOD=300

source /path/to/monitoring/alerts.sh
source /path/to/monitoring/smart-alerts.sh

sa_init

CONTAINERS=("web" "api" "worker" "cache")

while true; do
    for container in "${CONTAINERS[@]}"; do
        if docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null | grep -q true; then
            sa_register_recovery "container_down" "$container"
        else
            status=$(docker inspect -f '{{.State.Status}}' "$container" 2>/dev/null || echo "missing")
            sa_register_event "container_down" "$container" \
                "Container ${container} is ${status}"
        fi
    done

    sa_check_pending_alerts
    sa_cleanup_old_events
    sleep 30
done
```

## Tuning Guidelines

### Grace Period Selection

| Scenario | Recommended Grace Period |
|----------|-------------------------|
| Network flaps | 180-300s |
| Service restarts | 60-120s |
| Disk space | 30-60s |
| Critical infrastructure | 0s (immediate) |

### Recovery Threshold Selection

| Scenario | Recommended Threshold |
|----------|----------------------|
| Brief outages normal | 300-600s |
| Always want recovery alert | 60s |
| Only long outages matter | 900-1800s |

### Alert Fatigue Prevention

1. **Too many alerts?** Increase `SMART_ALERT_GRACE_PERIOD`
2. **Missing real issues?** Decrease `SMART_ALERT_GRACE_PERIOD`
3. **Too many recovery alerts?** Increase `SMART_ALERT_RECOVERY_THRESHOLD`
4. **Want all recoveries?** Set `SMART_ALERT_RECOVERY_THRESHOLD=0`

## Performance

| Operation | Typical Time |
|-----------|-------------|
| Event registration | ~10ms |
| Pending check (10 events) | ~100ms |
| Recovery registration | ~10ms |
| State file size | ~300 bytes/event |

## Comparison with alerts.sh

| Feature | alerts.sh | smart-alerts.sh |
|---------|-----------|-----------------|
| Rate limiting | Time-based | Event-based |
| Grace periods | No | Yes |
| Event aggregation | No | Planned |
| Recovery tracking | Basic | Advanced (downtime-aware) |
| State persistence | Minimal | Full event history |
| Best for | Simple alerts | Complex monitoring |

## See Also

- [ALERTS.md](ALERTS.md) - Base alerting library (required)
- [ARCHITECTURE.md](../ARCHITECTURE.md) - Dependency graph
- [ERROR_HANDLING.md](../foundation/ERROR_HANDLING.md) - Error handling integration
