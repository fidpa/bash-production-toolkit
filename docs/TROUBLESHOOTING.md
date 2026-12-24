# Troubleshooting

Common issues and solutions for the Bash Production Toolkit.

## Logging Issues

### No Log Output

**Symptoms:** Script runs but no log messages appear.

**Check 1:** Log level filtering
```bash
echo "LOG_LEVEL=$LOG_LEVEL"
# If LOG_LEVEL=ERROR, INFO messages are filtered
```

**Solution:** Lower the log level - **before** sourcing `logging.sh` (it is read
once, at source time; an assignment after `source` has no effect):
```bash
export LOG_LEVEL=DEBUG
source /path/to/logging.sh
```

**Check 2:** Console output and redirects
```bash
echo "LOG_TO_STDOUT=$LOG_TO_STDOUT"
```

`logging.sh` (v3.0.0+) writes all console output to **stderr**. A run with
`2>/dev/null` shows nothing, and `./script.sh > out.log` captures no log lines.

**Solution:** Enable console output and capture stderr as well:
```bash
export LOG_TO_STDOUT=true          # before sourcing
./script.sh > out.log 2>&1         # or: ./script.sh 2>&1 | tee out.log
```

**Check 3:** Expecting a log file?

File logging is opt-in since v3.0.0. Without `LOG_TO_FILE=true`, nothing is
written to `LOG_FILE` (default `${LOG_DIR}/script.log`) - except in a terminal
run with `LOG_TO_STDOUT=false`.

**Solution:**
```bash
export LOG_TO_FILE=true
export LOG_FILE="$HOME/logs/myapp.log"
```

### No Entries or Wrong Priorities in the Journal

**Symptoms:** A systemd service logs, but `journalctl -t myapp` shows nothing,
or `journalctl -p warning` misses warnings.

**Check 1:** Querying by identifier? The journal identifier is the name of the
process the unit starts (or the unit's `SyslogIdentifier=`), not `SCRIPT_NAME`.

**Solution:** Query by unit, or set an identifier in the unit file:
```bash
journalctl -u myapp.service -p warning
# or in the unit: SyslogIdentifier=myapp  ->  journalctl -t myapp
```

**Check 2:** Is stderr really the journal? Priorities are only written when
fd 2 of the script is the journal stream (`$JOURNAL_STREAM` matches fd 2). A
redirect like `ExecStart=/bin/sh -c 'run.sh 2>>/var/log/x'` or
`StandardError=file:...` switches the library to terminal mode.
```bash
systemctl show myapp.service -p StandardOutput -p StandardError
# expect StandardOutput=journal and StandardError=inherit (or journal)
```

**Check 3:** Still setting `LOG_TO_JOURNAL=true`? It was removed in v3.0.0
(one-time warning, then ignored) - nothing else is needed under systemd. The
`systemd-cat`/`logger` backends are gone as well.

**Check 4:** Searching structured fields? `KEY=VALUE` fields are part of the
message text, not separate journal fields:
```bash
journalctl -u myapp.service --grep 'INTERFACE=eth0'
```

### Log File Permission Denied

**Symptoms:** `WARNING: logging.sh: cannot write to log file ...` on stderr.

**Check:**
```bash
ls -la /var/log/myapp.log
ls -la /var/log/
```

The script keeps running, and the warning appears once. `logging.sh` never uses `sudo` for a
log file.

**Solutions:**

1. Use a writable location:
   ```bash
   export LOG_DIR="$HOME/logs"
   mkdir -p "$LOG_DIR"
   ```

2. Fix permissions:
   ```bash
   sudo touch /var/log/myapp.log
   sudo chown $USER:$USER /var/log/myapp.log
   ```

### Captured Values Contain Log Lines

**Symptoms:** A variable assigned via `var=$(some_function)` contains log
output in addition to the expected value. Downstream commands fail in
surprising ways — e.g. `sed: unterminated 's' command` when the multi-line
value is interpolated into a sed expression.

**Cause:** `logging.sh` before v3.0.0 printed console output to stdout, and
command substitution captures stdout. Since v3.0.0 all `log_*` output goes to
stderr, so this no longer happens with `logging.sh`.

**If you still see it:**

- Check the version: `grep -m1 '^# Version' /path/to/logging.sh` - upgrade to
  v3.0.0 or later.
- `simple-logging.sh` still prints `log_info`, `log_success` and `log_debug`
  to stdout. Redirect those calls (`log_info "..." >&2`) in functions whose
  output is captured, or use `logging.sh`.
- Look for plain `echo` diagnostics in the captured function.

Also validate captured values before using them in write operations
(`[[ "$ip" =~ ^[0-9.]+$ ]] || return 1`) — that stops any stray output from
reaching config files. See
[foundation/LOGGING.md](foundation/LOGGING.md#command-substitution-is-safe).

---

## Alert Issues

### Alert Not Sending

**Check 1:** Webhook URL configured?
```bash
echo "ALERT_WEBHOOK_URL=${ALERT_WEBHOOK_URL:-<not set>}"
```

**Solution:**
```bash
export ALERT_WEBHOOK_URL="https://your-mattermost/hooks/TOKEN"
```

**Check 2:** Webhook reachable?
```bash
curl -s -X POST "$ALERT_WEBHOOK_URL" \
  -H "Content-Type: application/json" \
  -d '{"text": "test"}' && echo "OK"
```

**Expected:** `OK` (HTTP 200 from webhook)

**If fails:**
- Check network connectivity to webhook host
- Verify webhook URL is correct and active
- Check firewall rules for the webhook host
- If TLS error with self-signed cert: set `ALERT_WEBHOOK_CACERT`

**Check 3:** Self-signed TLS?
```bash
# If webhook uses internal CA (e.g. step-ca), configure cert:
export ALERT_WEBHOOK_CACERT="/usr/local/share/ca-certificates/my-ca.crt"
```

### Rate Limiting Issues

**Symptoms:** Alert blocked when it shouldn't be.

**Check:** State file timestamp (in `STATE_DIR`; under systemd the default is the unit's
`StateDirectory=`)
```bash
cat /var/lib/alerts/.last_alert_YOUR_ALERT_TYPE
# Shows Unix timestamp of last alert
```

**Solutions:**

1. Clear rate limit:
   ```bash
   clear_rate_limit "YOUR_ALERT_TYPE"
   # or: rm /var/lib/alerts/.last_alert_YOUR_ALERT_TYPE
   ```

2. Reduce cooldown:
   ```bash
   export RATE_LIMIT_SECONDS=300  # 5 minutes
   ```

3. Several instances share one alert type? Give each its own cooldown (fifth argument):
   ```bash
   send_alert "SERVICE_DOWN" "nginx is down" "" "" "SERVICE_DOWN_nginx"
   ```

After the call, `ALERT_OUTCOME` is `suppressed` if the cooldown held the alert back.

### State Directory Permission Denied

**Symptoms:** `rate limiting is off` from alerts.sh, or `Smart alerts cannot record events`
from smart-alerts.sh. The same applies to `SMART_ALERT_STATE_DIR`.

**Check:**
```bash
ls -la /var/lib/alerts/
```

**Solutions:**
```bash
# Create with correct permissions
sudo mkdir -p /var/lib/alerts
sudo chown $USER:$USER /var/lib/alerts

# Or use user directory
export STATE_DIR="$HOME/.alerts-state"
mkdir -p "$STATE_DIR"
```

---

## Smart Alert Issues

### No Alerts Even With Events

**Check:** Event file exists?
```bash
ls -la /var/lib/smart-alerts/events/
```

**Check:** Grace period not yet elapsed?
```bash
cat /var/lib/smart-alerts/events/*.json | jq '.first_seen'
# Compare to current time
date +%s
```

**Solution:** Wait for grace period or reduce it:
```bash
export SMART_ALERT_GRACE_PERIOD=60  # 1 minute
```

### Recovery Alerts Not Sending

**Check:** Was alert ever sent?
```bash
cat /var/lib/smart-alerts/events/*.json | jq '.alert_sent'
```

**Check:** Downtime threshold met?
```bash
# Recovery only sends if downtime > SMART_ALERT_RECOVERY_THRESHOLD (default 300s)
```

**Solution:**
```bash
export SMART_ALERT_RECOVERY_THRESHOLD=60  # 1 minute
```

---

## Secure File Utils Issues

### Atomic Write Fails

**Symptoms:** `sfu_write_file` returns error.

**Check:** Directory writable?
```bash
ls -la $(dirname /path/to/file)
```

If it is, the temp file is created there. The write then fails when the disk is full or
the target is a directory; the old content stays.

If it is not, the write needs `sudo`. The error message names the step that failed; see
[Writing with sudo](foundation/SECURE_FILE_UTILS.md#writing-with-sudo) for the sudoers rules.
Only in this case the temp file goes to `$TMPDIR` (default `/tmp`):

```bash
ls -la "${TMPDIR:-/tmp}"
```

### Permission Not Applied

**Symptoms:** File created but wrong permissions.

**Check:** Permission parameter given?
```bash
# Without the third argument, sfu_write_file creates the file with mode 600
sfu_write_file "data" "/path/file"

# Explicit mode (any chmod mode works: 644, 0644, u=rw,go=r)
sfu_write_file "data" "/path/file" "644"
```

**Check:** Appending? `sfu_append_file` keeps the mode of an existing file and
creates a new one with 600 - it takes no permission argument.

---

## Device Detection Issues

### Always Returns "unknown"

**Check 1:** Hostname pattern matched?
```bash
hostname -s
```

**Check 2:** Config file exists?
```bash
echo "DEVICE_CONFIG_FILE=$DEVICE_CONFIG_FILE"
cat "$DEVICE_CONFIG_FILE"
```

**Solutions:**

1. Override manually:
   ```bash
   export DEVICE_OVERRIDE="my-server"
   ```

2. Use hostname patterns:
   ```bash
   # Hostname contains "router" → detected as "router"
   # Hostname contains "nas" → detected as "server"
   ```

3. Create config file:
   ```yaml
   # devices.yml
   devices:
     - id: my-server
       hostname: myhost
   ```

### Architecture Detection Wrong

**Check:**
```bash
uname -m
```

**Note:** aarch64 is normalized to arm64, amd64 to x86_64.

---

## Error Handling Issues

### Recovery Action Not Executed

**Symptoms:** `Recovery action refused: '...' is not a valid function name`
or `... function '...' is not defined`.

**Cause:** Since error-handling.sh v1.1.0 the recovery action is never
evaluated as a command string. It must be the name of a defined function.

**Solution:** Wrap the command in a function and pass its name:
```bash
restart_myservice() {
    sudo systemctl restart myservice   # may need a sudoers rule when non-interactive
}

handle_error 1 "Error" "component" restart_myservice
```

### safe_execute Refuses the Command

**Symptoms:** `safe_execute: command strings are no longer evaluated`,
return code 2.

**Cause:** `safe_execute` is deprecated since v1.1.0. It forwards a bare
function name to `safe_execute_fn` and refuses everything else.

**Solution:** Use the explicit wrappers:
```bash
# Command as argument array (never re-parsed by the shell)
safe_execute_cmd "Restart nginx" systemctl restart nginx

# Function, with an optional recovery function
safe_execute_fn sync_data "Sync data" restore_snapshot
```

### Error Trap Not Firing (or Firing Too Often)

**Check:** Which trap setup?
```bash
# Option 1: ERR trap + errtrace (set -E) in the calling shell -
# covers function bodies, command substitutions and subshells
set_error_traps

# Option 2: top-level only, shell options untouched
trap 'error_trap $LINENO "$BASH_COMMAND"' ERR
```

`set_error_traps` enables `set -E` itself; a separate `set -E` is not needed.
Without `-E` (option 2), failures inside functions do not trigger the trap.

**Know the caveats of `set_error_traps`:**
- Any non-zero status outside a condition triggers a trace, including
  `((i++))` at `i=0` and expected failures inside retry loops
- Commands tested by `if`/`while`/`!`/`&&`/`||` never trigger it, with or
  without `-E`
- `local x=$(cmd)` masks the failure of `cmd` (the status of `local` wins) -
  declare and assign separately

---

## General Debugging

### Enable Debug Mode

Most libraries support debug logging:

```bash
export DEBUG=true
export LOG_LEVEL=DEBUG
```

### Check Library Loaded

```bash
# Check include guard
echo "${_LOGGING_LOADED:-not loaded}"
echo "${MONITORING_ALERTS_LOADED:-not loaded}"
echo "${DEVICE_DETECTION_LOADED:-not loaded}"
```

### Verify Dependencies

```bash
# Check jq (for smart-alerts)
command -v jq && jq --version

# Check curl (for webhook alerts)
command -v curl && curl --version | head -1

# logging.sh needs no systemd tools (no systemd-cat/logger): journal
# detection uses coreutils stat and /proc, so Linux only
command -v stat
```

### Source Order Issues

Libraries must be sourced in dependency order:

```bash
# Correct order
source logging.sh          # No dependencies
source secure-file-utils.sh # Optional: logging.sh
source error-handling.sh   # Requires: logging.sh
source alerts.sh           # Optional: logging.sh, secure-file-utils.sh
source smart-alerts.sh     # Requires: alerts.sh
```

---

## Common Error Messages

| Message | Cause | Fix |
|---------|-------|-----|
| `logging.sh not found` | error-handling.sh can't find logging.sh | Ensure both in same directory |
| `jq: command not found` | smart-alerts.sh requires jq | Install jq: `apt install jq` |
| `ALERT_WEBHOOK_URL not configured` | Webhook URL not set | Export ALERT_WEBHOOK_URL |
| `Rate limited: Skipping alert` | Same alert sent recently | Wait for cooldown or clear state |
| `Failed to create directory` | No write permission | Check STATE_DIR permissions |

---

## Getting Help

1. **Enable debug mode** and capture output
2. **Check library loaded** (include guard variables)
3. **Verify dependencies** (jq, curl, systemd)
4. **Check state files** for unexpected values
5. **Open an issue** at [GitHub Issues](https://github.com/fidpa/bash-production-toolkit/issues)
