# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [4.0.2] - 2026-12-30: One installation layout, and documentation that names existing functions

The two documented ways to install the toolkit put the libraries in different places:
`install.sh` under `<prefix>/src/`, the system-wide installation in `docs/SETUP.md` directly
under the prefix. A script written for one did not find the libraries of the other. Both now
use `<prefix>/src/`, the layout of the clone. The functions of the libraries are unchanged,
and existing installations keep working.

### Changed

- **The system-wide installation puts the libraries under
  `/usr/local/lib/bash-production-toolkit/src/`.** Option 3 in `docs/SETUP.md` runs
  `install.sh --prefix` instead of `cp -r src/*`, and the sample configuration and cron file
  there point to the new path.
- **`install.sh` warns about a second copy of the libraries directly under the prefix.** Such a
  copy is not updated, so scripts that load it would keep running the old version. The script
  names the directory and leaves it in place.

### Fixed

- **`examples/02-file-operations.sh` runs without an error.** It called `sfu_count_lines`, which
  does not exist, and still exited with 0.
- **`src/README.md` lists functions that exist** for `simple-logging.sh`, `secure-file-utils.sh`
  and `smart-alerts.sh`.
- **`install.sh` exits with 1 when it cannot write `init.sh`.** It used to report a complete
  installation.
- **Links to the `simple-logging.sh` section of `docs/foundation/LOGGING.md` reach it.**
- **The README counts the tested libraries correctly.** `path-calculator.sh` has unit tests, only
  `simple-logging.sh` has none.
- **The issue chooser links to the documentation** instead of GitHub Discussions, which this
  repository does not use (`.github/ISSUE_TEMPLATE/config.yml`).

### Tests and CI

- `tests/test-install.sh` runs `install.sh` and the commands from `docs/SETUP.md` in a temp
  directory. `tests/smoke-examples.sh` fails on shell errors such as an unknown function, and
  `tests/test-docs.sh` checks the function names in `src/README.md` and the links between the
  pages.
- ShellCheck in `ci.yml` fails on warnings, as `CONTRIBUTING.md` asks for, and covers
  `install.sh`. `simple-logging.sh` v1.2.2 has a directive for this and no other change.

### Upgrade notes

Only if you installed with `cp -r src/*` from `docs/SETUP.md`:

1. Install again as described in option 3 of `docs/SETUP.md`.
2. Add `/src` to the toolkit path in your scripts and configuration, for example
   `TOOLKIT="/usr/local/lib/bash-production-toolkit/src"`.
3. Delete `foundation/`, `monitoring/` and `utilities/` directly under the prefix.

Until step 2, your scripts keep loading the old copy.

## [4.0.1] - 2026-12-24: Alerts that arrive, safer file writes, and libraries that leave the calling script alone

This is the first published release of the 4.x line. `v4.0.0` is tagged, but no release was
published for it, because ShellCheck 0.12 rejected a line in one test file. The libraries
are identical. **If you come from 3.x, this is a major release:** read the 4.0.0 notes
below, including the upgrade notes.

### Fixed

- **`tests/test-secure-file-utils.sh` passes ShellCheck 0.12** (SC2218).

## [4.0.0] - 2026-12-24: Alerts that arrive, safer file writes, and libraries that leave the calling script alone

Alerts got lost, a file write could be hijacked by another local user, and sourcing a
library could change how the calling script behaves. Three fixes make calls fail that used
to report success, so this is a major release; the upgrade notes at the end of this section
list what a consumer has to do.

### Security

- **`secure-file-utils.sh` v2.0.0 no longer trusts a temp directory that someone else
  created (CWE-379).** Files were written through `/tmp/bash-toolkit-secure-<user>`, and an
  existing directory of that name was used without checking its owner. Another local user
  could create it first and replace the content of any file written through the library,
  including files written by root, while the call returned 0. The temp file now lies next
  to the target. The directory under `/tmp` is only used for `sudo mv`, and only if it
  belongs to the caller. All versions before this one are affected, unless
  `STATE_DIRECTORY` or a private `TMPDIR` is set.
- **Breaking:** **`on_device` and `not_on_device` in `device-detection.sh` v2.0.0 pass
  their arguments on unchanged (CWE-95).** They joined them to one string and gave it to
  `eval`, so a file name with a space became two, and a value like `$(...)` was executed.
- **`alerts.sh` v2.2.0 keeps the webhook URL out of the process list (CWE-214).** The URL
  contains the token of the channel. It was an argument of `curl`, together with the
  message, and every local user could read both while an alert was being sent. If other
  people have accounts on the machine, create a new webhook.
- **Text after a line break no longer passes for a log entry of its own (CWE-117).** In the
  log file, `logging.sh` v3.1.0 and `simple-logging.sh` v1.2.1 put timestamp and level on
  every line of a message.
- **The release workflow gives its write token to no third-party action.** GitHub actions
  are pinned to a commit, and a release is only published after the checks have passed on
  the tagged commit.

### Changed

- **Breaking:** **`check_backup_target` in `backup-safety.sh` v2.0.0 refuses a target on
  the root partition.** It printed a warning and returned 0, although the README said
  "refuses". An unmounted drive outside `/mnt` therefore filled the root partition, the
  very accident the library was written against. No directory is created for a refused
  target. `BACKUP_ALLOW_ROOT=true` restores the old behavior.
- **Breaking:** **Writing with sudo keeps the owner and mode of an existing file.** Where
  the target directory is not writable, `secure-file-utils.sh` v2.0.0 runs `sudo chown`
  before `sudo mv`. A `root:root 644` file became `caller:caller 600` before, unreadable
  for other services, and the call returned 0. If the owner cannot be kept, the call
  returns 1 and the file stays as it is.
- **Each identifier has its own cooldown in `smart-alerts.sh` v2.3.0**, for critical events
  and recovery messages, and in `send_recovery_alert`. The second critical service to fail
  within `RATE_LIMIT_SECONDS` was never reported, so expect more alerts than before.
- **The script's own functions survive sourcing.** `logging.sh` v3.1.0 defines `log`,
  `info`, `notice`, `warn`, `warning`, `error`, `debug`, `critical`, `success` and `failure`
  only if the script has no function of that name; an `error()` that ends the script used
  to be replaced by one that does not. `retry.sh`, `alerts.sh`, `smart-alerts.sh` and
  `path-calculator.sh` no longer load `logging.sh` over existing `log_*` functions, so a
  script that uses `simple-logging.sh` keeps its log file.
- **Breaking:** **`logging.sh` v3.1.0 never writes a log file with sudo.** It started
  `sudo mv` for every line if the file was not writable, and hid the result. It now reports
  an unwritable file once and goes on. With `LOG_TO_STDOUT=false` the lines go to stderr;
  they used to disappear. A device or pipe as `LOG_FILE`, such as `/dev/null`, is written to
  directly; as root, the file used to take its place.
- **`alerts.sh` and `smart-alerts.sh` use the `StateDirectory=` of a systemd unit** if
  `STATE_DIR` or `SMART_ALERT_STATE_DIR` is not set, as `docs/ARCHITECTURE.md` said. A unit
  with `User=` could not write to `/var/lib/alerts`, so it had no rate limit and lost its
  events.
- **A hostname like `api01` or `pipeline` is no longer a Raspberry Pi** for
  `detect_device`. `pi`, `rpi` or `raspi` must be a word of the hostname (`pi4`, `my-pi`),
  or the hardware must be one (`homepi`).

### Added

- **`send_alert` in `alerts.sh` v2.2.0 sets `ALERT_OUTCOME`** to `sent`, `suppressed` or
  `failed`. Its return value stays 0 for an alert that the rate limit suppressed. A fifth
  argument, `rate_key`, gives instances of one alert type separate cooldowns.
- **`SMART_ALERT_RETRY_INTERVAL`** (default `300`) is the pause between two attempts to
  deliver the same alert, because one attempt can block for up to 40 seconds.
- **Unit tests for eight more libraries**, and a test that the functions named in
  `src/*/README.md` exist.

### Fixed

- **`smart-alerts.sh` v2.3.0 marks an event as alerted only once its alert was delivered.**
  A failed or suppressed alert counted as reported and never arrived, even with the webhook
  back and the outage still going on. The event now stays pending and is retried.
  `sa_cleanup_old_events` keeps it for up to 7 days instead of dropping it after the quiet
  period.
- **Smart alerts have the severity of their event type.** `SERVICE_DOWN` was sent as info
  instead of critical, because the identifier was appended to the type.
- **An unusable state directory is reported.** Without one, events disappeared while every
  function returned 0. `sa_init`, `sa_register_event`, `sa_check_pending_alerts` and
  `sa_cleanup_old_events` return 1 now, and the log contains the lost event; a critical one
  is sent anyway. `alerts.sh` logs that its rate limit is off.
- **A webhook can no longer hold up the calling script.** `curl` waits as long as a 429 or 503
  answer asks for with `Retry-After`, three times. Retries end after 30 seconds now.
- **A message over 128 KB is delivered.** It was sent as an empty request, and counted as
  delivered if the webhook accepted that.
- **Different events no longer share a state file in `smart-alerts.sh`.** `disk` with `/var`
  and `disk` with `var` had one, as had `a` with `b_c` and `a_b` with `c`. The second event was
  never reported, and its recovery cleared the first. Cooldowns in `alerts.sh` are kept apart
  in the same way. A very long identifier no longer makes a file name that cannot be written.
- **An unreadable event file no longer leads to alerts without text.** After a full disk, an
  empty file sent them again and again, and the event itself was never reported. The next
  registration replaces it.
- **The documented Discord URL works.** It lacked `/slack` at the end, without which Discord
  rejects every message.
- **`check_backup_target` accepts a drive that is mounted deeper than the first level**, such
  as `/mnt/nas/backup`, and `pre_backup_checks` works without a minimum under `set -u`.
- **`LOG_FORMAT=compact` writes the log file** with `LOG_TO_FILE=true`, and
  **`LOG_FORMAT=json` creates its directory.** Both wrote nothing, without a message.
- **JSON log lines are always valid.** Control characters, such as color codes, are escaped,
  and `log_info_structured`, `log_notice_structured` and `log_error_structured` write JSON too.
- **`LOG_ROTATE_SIZE` accepts `10m`, `10MB` and `10MiB`** besides `10M`. These values turned
  rotation off; a value that is not a size is logged as an error now.
- **`to_project_relative` in `path-calculator.sh` v1.1.0 no longer loops forever on a relative
  path** outside a repository, and refuses a path that leaves the project through `..`.
- **`sfu_validate_path` accepts paths below the base `/`.** It refused every path there, and
  `/` was the default. A call without a base still fails, but says why.
- **Two instances of one script no longer delete each other's temp files** with
  `sfu_setup_wd_protection`; the write of the other one failed.
- **`STATE_DIRECTORY` with several entries works.** Every write that needed the temp directory
  failed.
- **`detect_device` works after `unset _DETECTED_DEVICE` under `set -u`**, and errors of `yq`
  in the device config are shown.
- **Example 07 cannot be started twice.** A refused second start deleted the lock of the
  running instance, so the third one ran next to it. A symbolic link as lock file is refused.
- **The documentation matches the code:** `src/utilities/README.md` listed eleven functions
  that do not exist, the system-wide installation in `docs/SETUP.md` was unreadable for normal
  users, the YAML device map had the wrong structure, and the examples for a Docker deployment
  and a disk monitor hid failures. The pages now also say that nothing rotates on its own,
  that the error handlers act and do not only diagnose, and that `toolkit.env` has to be
  loaded in the script itself.
- **Replacing a file is atomic wherever the target directory is writable.** With the target
  on another filesystem than `/tmp`, `mv` copied: readers saw missing or partial files, and a
  full disk destroyed the old content. A write through `sudo` still goes through `/tmp`.
- **`PID` is no longer read-only after sourcing `secure-file-utils.sh`** or anything that
  loads it. `PID=$!` failed, and `kill "$PID"` hit the script itself. `SCRIPT_NAME`,
  `SCRIPT_PATH` and `SCRIPT_DIR` stay writable, too.
- **An own file in a directory that is not writable goes through sudo**, as documented.
  `sfu_write_file` always failed there.
- **A directory as target is refused.** The content ended up in it under a random name, and
  the call returned 0.
- **`rotate_log` deletes only files it rotated itself.** It also deleted other files named
  `NAME.*`, including those in subdirectories and sometimes the log it had just rotated.
- **JSON log fields keep values with spaces.** `reason=No space left` became
  `"reason":"No"`.
- **Scripts with `set -e` survive three more calls:** `retry_with_backoff` in `retry.sh`
  v1.1.0 after a failing attempt (it now retries), `check_backup_target` after passed
  checks, and `log_info` with a log directory that cannot be created. Bash ignores `set -e`
  inside a retried command, so a function passed to `retry_with_backoff` must return its
  errors itself; see `docs/utilities/RETRY.md`.
- **`register_device` takes effect.** `detect_device` never looked at the registered
  patterns.
- **`handle_docker_error` in `error-handling.sh` v1.1.1 leaves a container in state
  `created` alone.** It removed it, along with its start parameters.
- **`is_on_root_partition` no longer loops forever** on a relative path that does not exist.
- **Fallback log functions write to stderr.** "Command succeeded after ..." from `retry.sh`
  ended up in the captured output of the command.

### Upgrade notes

**device-detection.sh:** pass a command and its arguments, not a string. A string fails with
"command not found".

```bash
# Before (v1.0.0): one string, evaluated
on_device "server" "docker compose pull && docker compose up -d"

# After (v2.0.0): command and arguments, or the name of a function
on_device "server" systemctl restart nginx
update_stack() { docker compose pull && docker compose up -d; }
on_device "server" update_stack
```

If you call `register_device`, `detect_device` now returns your device names.

**backup-safety.sh:** if you back up to the root partition on purpose, set
`BACKUP_ALLOW_ROOT=true`. The default `BACKUP_BASE_DIR=/opt/backups` is on the root partition
on many systems.

**secure-file-utils.sh:** scripts that write with sudo need a sudoers rule for `chown` besides
the one for `mv`; `docs/foundation/SECURE_FILE_UTILS.md` has both. Watchers on a target
directory see a `.sfu.*` file for a moment. Delete leftover `/tmp/bash-toolkit-secure-*`
directories that do not belong to the user in their name.

**alerts.sh and smart-alerts.sh:**

- `clear_rate_limit "<type>_CRITICAL"` no longer matches a critical smart alert. The key is
  `<type>_CRITICAL_<identifier>`.
- `sa_*` functions can return 1. A script with `set -e` and an unusable state directory ends
  there; use `|| true` if it should go on.
- `smart-alerts.sh` needs a state directory that the calling user can write. A directory of
  root counts as unusable, even with passwordless `sudo`.
- The libraries report through your `log_*` functions if you have them. They have to return;
  one that exits ends the script from inside the library.
- In a systemd unit with `StateDirectory=`, the state moves there once, unless `STATE_DIR` and
  `SMART_ALERT_STATE_DIR` are set. A cooldown or an open event is forgotten, so one alert can
  arrive twice. To stay where you are, set both variables to the old directories.
- If you used `config/toolkit.env.example`: it no longer sets the two variables.

**logging.sh:**

- If a normal user logs to `/var/log`, create the file once and change its owner. `sudo` is no
  longer used for it.
- Programs that read the log file see timestamp and level on every line of a multi-line
  message.
- If your script defines `log()` or `error()` before sourcing and relied on the library
  replacing it, remove your function.
- With `LOG_FORMAT=json`, pass each field as its own argument. `log_info "msg" "A=1 B=2"`
  is one field `A` with the value `1 B=2` now, not two.
- Files next to the log that logrotate created (`app.log.1`) are no longer counted or deleted
  by `rotate_log`.

## [3.0.0] - 2026-10-03: Logs reach the journal with their priority, and no library evaluates caller strings

Under systemd, every line `logging.sh` wrote reached the journal at priority info, because
the journal captured it from stdout. `journalctl -p warning` and `journalctl -p err` showed
nothing, whatever the script logged. This release moves all log output to stderr and,
when stderr is the journal, prefixes each line with its priority. That changes where log
lines go and when a log file is written, so it is a major release; the upgrade notes at
the end of this section list what a consumer has to do. In the same release,
`error-handling.sh` stops passing caller-supplied strings to `eval`, and four further
libraries take fixes that were found in production use.

### Changed
- **Breaking:** **`logging.sh` v3.0.0 writes all console output to stderr.** This covers
  `log_*`, `log_json`, the `*_structured` variants and `LOG_FORMAT=compact`. stdout stays
  free for what a function returns, so a function that logs inside `$(...)` no longer
  hands its log lines to the caller as part of the result. `LOG_TO_STDOUT` keeps its name
  and now switches console output on stderr on or off.
- **Breaking:** **Under systemd, each log line reaches the journal with its own
  priority.** When stderr is the journal stream (`JOURNAL_STREAM` matches file
  descriptor 2), `logging.sh` writes `<N>[LEVEL] message`, one priority prefix per line of
  a multi-line message, without its own timestamp, and ignores `LOG_TO_STDOUT`.
  `journalctl -u <unit> -p warning` now shows warnings and errors only. Detection happens
  on the first log call, not at source time, and needs `/proc` (Linux); elsewhere the
  library stays in terminal mode.
- **Breaking:** **`logging.sh` writes a log file only with `LOG_TO_FILE=true`.** The
  default is `false`, for `log_json` as well. A terminal run with `LOG_TO_STDOUT=false`
  still writes the file, so it never goes silent. `LOG_FILE` defaults to
  `${LOG_DIR}/script.log`.
- **Breaking:** **`LOG_TO_JOURNAL` and `log_to_journald_modern()`,
  `log_to_journald_structured()` and `log_to_journald_legacy()` were removed.** The
  journal no longer needs `systemd-cat` or `logger`. Setting `LOG_TO_JOURNAL=true` prints
  a one-time warning on stderr and has no other effect. Structured `KEY=VALUE` fields are
  appended to the message text instead of being sent as journald fields, and the journal
  identifier is the process name or the unit's `SyslogIdentifier=`, not `SCRIPT_NAME`.
- **Breaking:** **Sourcing `logging.sh` no longer installs an EXIT trap.**
  `LOG_PERFORMANCE` defaults to `false`; with `LOG_PERFORMANCE=true`, set before
  sourcing, the metrics line at exit comes back. A caller's own EXIT trap is no longer
  replaced by default.
- **Breaking:** **`logging.sh` needs Bash 4.2.** It formats timestamps with
  `printf '%(...)T'` instead of a `date` call per line and already used `declare -g`.
  `install.sh` checks for 4.2 now.
- **Breaking:** **`handle_error` in `error-handling.sh` v1.1.0 runs its recovery action
  only as a function.** `recovery_action` must name a defined function. A command string
  is refused with an error, and the original exit code is returned; it is never passed to
  `eval` (CWE-95). A string built from untrusted input used to run as shell code.
- **Breaking:** **`safe_execute` in `error-handling.sh` v1.1.0 no longer evaluates its
  command string.** It is deprecated. A bare function name is forwarded to
  `safe_execute_fn()`; any other string is refused with return code 2 and a migration
  hint, instead of failing silently.
- **Sourcing `secure-file-utils.sh` v1.2.0 no longer changes the umask.** The library set
  `umask 077` at file scope, which took effect in every script that sourced it, directly
  or through `logging.sh` or `simple-logging.sh`, and in all of their child processes.
  Its temp directory is created with a umask scoped to a subshell.
- **`sfu_append_file` in `secure-file-utils.sh` v1.2.0 appends in place when the caller
  can write the target.** It used to copy the whole file to a temp file and move it back
  on every call. An existing file now keeps its mode, owner and inode, so `tail -f`,
  hard links and logrotate keep working, and lines appended concurrently by another
  writer are no longer lost. A crash mid-write can leave a partial last line. New files
  are still created `600`. Symlinks and targets the caller cannot write keep the
  copy-and-replace path; `sudo mv` is used only when the target directory is not
  writable.
- **`sfu_setup_wd_protection` in `secure-file-utils.sh` v1.2.0 chains its cleanup onto an
  existing EXIT trap.** It replaced any EXIT trap set before it, including the metrics
  handler of `logging.sh`, and its INT/TERM trap returned without re-raising, so a script
  kept running after Ctrl-C or SIGTERM. The cleanup now runs first, the exit code is kept,
  and signals terminate the script.
- **`sfu_heredoc` in write mode ends the file with a newline**, like the heredoc itself.
  A heredoc write followed by `sfu_heredoc --append` glued two lines together, and
  Prometheus textfiles written this way lacked the final newline that node_exporter
  requires.
- **`send_alert` in `alerts.sh` v2.1.0 releases its rate-limit slot when delivery
  fails.** The next call for the same alert type retries instead of staying silent for
  `RATE_LIMIT_SECONDS`. A missing `ALERT_WEBHOOK_URL` also leaves no timestamp.
- **The documentation states what the code does.** Every library page, `README.md`,
  `docs/SETUP.md`, `docs/ARCHITECTURE.md`, `docs/TROUBLESHOOTING.md` and
  `config/toolkit.env.example` follow the changes above. `docs/foundation/LOGGING.md` has
  new "Output Channels" and "Migrating from v2.x" sections. Beyond this release's
  changes: `send_recovery_alert` sends only when the caller has created the
  `${STATE_DIR}/.smart_<type>_<id>` marker, and the docs now say so;
  `sa_register_event` returns 0 in every case; `RECOVERY_MODE` is not read by any
  function; `SMART_ALERT_AGGREGATION_WINDOW` is reserved and has no effect; `jq` is
  required by `smart-alerts.sh` only; `path-calculator.sh` needs GNU `realpath`; and the
  function lists in `src/foundation/README.md` name only functions that exist.
- **`SECURITY.md` names 3.x as the supported line.** The 2.x line gets no backports,
  including the `eval` fix above.

### Added
- **`safe_execute_cmd` and `safe_execute_fn` in `error-handling.sh` v1.1.0 run work
  without `eval`.** `safe_execute_cmd "description" cmd arg...` takes the command as an
  argument array, which is never re-parsed by the shell. `safe_execute_fn fn
  "description" [recovery_fn]` runs a defined function with an optional recovery
  function.
- **`sa_cleanup_old_events [max_quiet_seconds]` in `smart-alerts.sh` v2.2.0.** An event
  that alerted but never received `sa_register_recovery` stayed silent forever, because
  its state file kept the "alerted" flag. The function drops events not seen within
  `SMART_ALERT_QUIET_PERIOD` (default `3600`) without sending a recovery message, treats
  unreadable state files as stale, and does nothing while `SMART_ALERT_ENABLED` is not
  `true`. Call it periodically, next to `sa_check_pending_alerts`.
- **`sfu_heredoc --perms MODE` in `secure-file-utils.sh` v1.2.0** sets the file mode in
  write mode (default `600`).

### Fixed
- **`send_alert` in `alerts.sh` v2.1.0 reports a rejected alert as failed.** Delivery was
  judged by curl's exit code, which is 0 on HTTP 4xx and 5xx, so a webhook that rejected
  every message (revoked token, deleted channel, malformed payload) was logged as "Alert
  sent". Only a 2xx status counts now, curl's retries still apply to retryable statuses,
  and the error log names the HTTP status or "no HTTP response" for DNS, TLS and timeout
  errors.
- **`sfu_append_file` no longer leaves temp files behind** when copying the existing
  target fails; repeated calls filled the temp directory with orphaned files.
- **Sourcing `error-handling.sh` v1.1.0 twice is harmless.** The include guard
  `_ERROR_HANDLING_LOADED`, documented in `docs/ARCHITECTURE.md`, was missing; a second
  source printed six "readonly variable" errors and reset `ERROR_COUNT` and
  `WARNING_COUNT` to 0.
- **`path-calculator.sh` v1.0.1 logs its errors instead of failing on them.**
  `pc_log_error` and `pc_log_debug` were only defined when `logging.sh` was not found,
  which in the toolkit layout is never, so every error and debug path ended in "command
  not found". Both are always defined now and write to stderr, and `VERBOSE=true` shows
  debug output as documented.
- **Calling a `path-calculator.sh` function without arguments returns 1** instead of
  aborting a `set -u` caller with "unbound variable". `sfu_heredoc` returns 1 in that
  case as well; `safe_execute_cmd` and `safe_execute_fn` return 2.
- **`log_json` writes its file without `secure-file-utils.sh`.** It used the library's
  append function only, so without it the JSON log file was never written.
- **`examples/01-logging-basics.sh` shows its debug line.** It set `LOG_LEVEL=DEBUG` after
  sourcing, when the level was already fixed. `examples/05-error-handling.sh` uses the
  new wrappers and a recovery function.

### Upgrade notes

**logging.sh**, where log lines go:

```bash
# Before (v2.x): log lines on stdout, file written on every call
./my-script.sh > run.log            # captured the log lines
LOG_TO_JOURNAL=true ./my-script.sh  # sent lines to journald via systemd-cat

# After (v3.0.0): log lines on stderr, file only on request
./my-script.sh 2> run.log           # or: LOG_TO_FILE=true ./my-script.sh
./my-script.sh 2>&1 | logger -t my-script   # cron: hand stderr to the journal
# under systemd nothing is needed; journalctl -u <unit> -p warning works
```

- Pipes and redirects that captured log lines from stdout need `2>` or `2>&1`.
- Scripts that relied on the log file set `LOG_TO_FILE=true` before sourcing.
- Remove `LOG_TO_JOURNAL`. Under systemd, stderr is the journal; from cron, pipe stderr to
  `logger`. Calls to `log_to_journald_*` fail with "command not found" and have to go.
- `journalctl -t <SCRIPT_NAME>` no longer matches. Use `journalctl -u <unit>`, or set
  `SyslogIdentifier=` in the unit.
- Structured fields are part of the message text: query them with
  `journalctl -u <unit> --grep 'KEY=VALUE'`.
- For the metrics line at exit, set `LOG_PERFORMANCE=true` before sourcing.
- Workarounds that redirected `log_*` to stderr inside `$(...)` functions can stay; they
  are no longer needed.

**error-handling.sh:**

```bash
# Before (v1.0.1): strings, evaluated
safe_execute "docker start nginx" "Starting nginx" "docker restart nginx"
handle_error 1 "Config missing" "app" "cp config.example config"

# After (v1.1.0): argument arrays and function names, never evaluated
safe_execute_cmd "Starting nginx" docker start nginx
restore_default_config() { cp config.example config; }
handle_error 1 "Config missing" "app" restore_default_config
```

**secure-file-utils.sh:** Directories created with a plain `mkdir` by `logging.sh`,
`simple-logging.sh`, `alerts.sh`, `smart-alerts.sh` and `backup-safety.sh` follow the
caller's umask now, typically `755` instead of `700`; file contents written through
`sfu_*` stay `600`. Set a umask in the script, or create the directories beforehand, if
they must stay private. Files written by `sfu_heredoc` end with a newline.

**alerts.sh:** A webhook that answers with a non-2xx status now makes `send_alert` return
1 and log an error, where it returned 0 before. A failing endpoint is retried on the
next call instead of being rate-limited.

## [2.4.9] - 2026-08-29: The README states its limits, and the configuration matches the code

### Changed

- **The README states its limits next to its features, and its configuration
  table matches the code.** The fact pass against the README quality standard
  turned up a dead anchor (`LOGGING.md#simple-loggingsh`, a heading that does not
  exist), `jq` listed as optional although `smart-alerts.sh` refuses to load
  without it, `install.sh` and `config/toolkit.env.example` documented nowhere,
  and `sfu_write_file` shown with its `600` default while the surrounding text
  spoke of a config file. The README now carries a Scope section (libraries and
  not a service, hygiene and not a security boundary, Linux first, one library
  under unit test), a configuration table with every default read from the source,
  and the `install.sh --help` output verbatim. `config/toolkit.env.example` gained
  the `RETRY_*`, `BACKUP_*` and `SMART_ALERT_ENABLED` blocks it was missing, so
  code, example config and README name the same options, and `docs/SETUP.md`
  gained the `retry.sh` and `backup-safety.sh` sections plus the two smart-alert
  variables its tables had never listed.

### Fixed

- **`install.sh` prints a source line that works.** The closing hint offered
  `source "${BASH_TOOLKIT_LIB}/logging.sh"` without the subdirectory, so
  following it verbatim after an install failed with "No such file or directory".
  The libraries keep their `foundation/`, `monitoring/` and `utilities/` layout
  under the prefix; the hint now says so.
- **`SECURITY.md` names the version line that is actually maintained.** The table
  listed 1.x.x as supported and everything below 1.0 as unsupported, unchanged
  since before v2.0.0. Supported is 2.x.x; the 1.x line ended with the v2.0.0
  webhook rewrite and gets no backports.

## [2.4.8] - 2026-08-28: GitHub identifies the project as MIT-licensed

### Changed

- **The repository page shows the MIT licence, and licence-filtered searches
  find the project.** `LICENSE` carried the repository URL on its own line
  under the copyright notice. GitHub reads a licence text with an extra line as
  modified and reports `NOASSERTION`, which leaves the licence field on the
  repository page empty. The line is gone; the MIT text and the copyright
  notice are byte-for-byte unchanged, and the URL is still in `README.md`.

## [2.4.7] - 2026-08-27: The editorial section states what holds, not how much did not

A release page says what now holds. How long something was wrong and how many statements a
check did not survive address the maintainer, not the reader, and they push the corrections
themselves into the background. The rule this repository follows now is that the tally
stays out of the release page while every correction keeps its own entry, with its effect
and its anchor in the code.

### Changed
- **The `[2.4.4]` section opens with what was put right, not with a count of what was
  wrong.** Its introduction no longer carries the number of corrected statements or the
  span of time they had stood. Each correction stays exactly where it was, as its own
  entry with its effect and its file, function or tag reference.

### Upgrade notes

Nothing to do. No library file, function name, configuration variable or measured value
changed in this release. What changed is the wording of one changelog paragraph.

## [2.4.6] - 2026-08-27: Release notes match the tag they are published under

A release whose headline mentions another version number used to make the workflow serve
the wrong section. Tagging v2.4.5, whose headline reads "One unsupported claim removed
from the 2.4.0 section", meant that an extraction for version 2.4.0 matched the 2.4.5
heading first, because the match was a plain substring search over the whole line.

### Fixed
- **The release workflow selects a changelog section by its heading, not by a substring
  anywhere in the line.** `.github/workflows/release.yml` matches the literal prefix
  `## [VERSION]` at column 1 via awk's `index()`. A regex was not an option here: the
  brackets need escaping that does not survive the shell, and an unescaped `[` turns the
  pattern into a character class that matches nothing. Both the body extraction and the
  title extraction added in 2.4.4 used the substring form. If no section matches, the
  body extraction still fails the workflow and the title still falls back to the bare tag
  name.

### Upgrade notes

Nothing to do. This release changes CI behaviour only, and only for future tags.

## [2.4.5] - 2026-08-27: One unsupported claim removed from the 2.4.0 section

Follow-up to the editorial pass in 2.4.4. No library code changed. A sentence that pass
had left standing turned out to have no basis in the repository.

### Fixed
- **The 2.4.0 section no longer claims a semantics that was never documented.** It read
  "This matches the semantics `log_error_structured()` had always documented". Neither
  `src/foundation/logging.sh` nor `docs/foundation/LOGGING.md` says anything about
  `ERROR` and `CRITICAL` bypassing the level check, at `v1.0.0` or at `v2.3.0`; the
  function carries no doc comment at all. The behaviour the entry describes is real, only
  the justification was not. The entry now states what changed and why it matters,
  without appealing to documentation that does not exist.

### Upgrade notes

Nothing to do. This release changes one paragraph of changelog text.

## [2.4.4] - 2026-08-27: Editorial pass over the changelog

Editorial release. No library code changed. Every section below 2.4.4 was rewritten
against a written rule set for release messages: entries now lead with what changes for
an operator instead of with the code that changed, each release gets an opening paragraph
that names the symptom before the fix, and the file is plain ASCII. Statements of fact are
corrected where the repository contradicted them; they are listed below.

### Fixed
- **A breaking change shipped in 2.1.0 was documented as a documentation update.** The
  2.1.0 section read "Version references updated across docs, examples, and install.sh".
  In fact `logging.sh` dropped `log_warn()` and `log_warn_structured()` without leaving
  aliases, renamed the constant `LOG_LEVEL_WARN` to `LOG_LEVEL_WARNING`, and changed the
  level string written into every log line from `WARN` to `WARNING`. The 2.1.0 section
  now carries a `**Breaking:**` entry and `### Upgrade notes`.
- **The 2.4.2 section claimed 12 documentation references, the diff contains 15.** Counted
  in `git diff v2.4.1 v2.4.2 -- docs/`: three in `docs/ARCHITECTURE.md`, six in
  `docs/README.md`, four in `docs/foundation/LOGGING.md`, one each in
  `docs/foundation/SECURE_FILE_UTILS.md` and `docs/monitoring/SMART_ALERTS.md`. The count
  of five files was correct.
- **The 2.4.0 section attributed a shell-flag leak to "all three foundation libraries".**
  At `v2.3.0` the libraries carrying a file-scope `set -uo pipefail` were
  `src/foundation/secure-file-utils.sh`, `src/foundation/simple-logging.sh` and
  `src/monitoring/smart-alerts.sh`. Two of the three were foundation libraries, the third
  was a monitoring library.
- **Release v1.2.2 had no changelog section.** Its release page carried nothing but the
  generated compare link. The section below was reconstructed from the tag annotation and
  the `v1.2.0..v1.2.2` diff.

### Changed
- **Tagging a release now produces a release title, not just a version number.**
  `.github/workflows/release.yml` reads the headline from the changelog section heading
  and passes it to `softprops/action-gh-release` as `name`. Without it the action falls
  back to the tag name, which is how the last five releases ended up titled `v2.3.0`,
  `v2.2.0` and so on. If a section has no headline, the workflow falls back to the plain
  tag name rather than failing the release.

### Upgrade notes

Nothing to do. No library file, function name, configuration variable or measured value
changed in this release. What changed is the wording of past changelog sections and the
title the release workflow sets.

## [2.4.3] - 2026-08-11: Examples runnable the way the docs describe

`README.md` and `examples/README.md` had always documented direct invocation
(`./examples/01-logging-basics.sh`), but the files carried mode `644`. Following the
documentation literally failed with `Permission denied`. The regression stayed unnoticed
because `bash examples/01-logging-basics.sh` still worked and is what most readers try
next.

### Fixed
- **The example scripts and the installer can be run the way the documentation says.**
  Seven scripts under `examples/` and `install.sh` went from mode `644` back to `755`
  (`git ls-tree -r v2.4.3 examples/ install.sh` shows the modes). No script content
  changed.

## [2.4.2] - 2026-08-08: Documentation versions match the libraries

Maintenance release. No library code changed. Every version number in the documentation
now matches the `# Version:` header of the library it describes, and release notes are
built from this changelog instead of from commit messages.

### Fixed
- **A consumer reading the documentation could no longer tell which library version a
  fix landed in.** Fifteen version references across five files had drifted. Six of the
  ten libraries advertised a version they had outgrown: `logging.sh` (2.0.0 to 2.1.0),
  `simple-logging.sh` (1.0.0 to 1.2.0), `secure-file-utils.sh` (1.0.0 to 1.1.0),
  `error-handling.sh` (1.0.0 to 1.0.1), `smart-alerts.sh` (2.0.0 to 2.1.0) and
  `backup-safety.sh` (1.0.0 to 1.1.0). Affected were the directory tree in
  `docs/README.md`, the dependency graph in `docs/ARCHITECTURE.md`, and the heading lines
  of `docs/foundation/LOGGING.md`, `docs/foundation/SECURE_FILE_UTILS.md` and
  `docs/monitoring/SMART_ALERTS.md`. The library headers were correct throughout, only
  the documentation lagged. One reference, `simple-logging.sh (v1.1.1)` in
  `docs/foundation/LOGGING.md`, named a version that never existed: the file went from
  1.0.0 (v2.1.0) straight to 1.2.0 (v2.4.0). This matters for a sourced library, where
  the header version is how a consumer decides whether the fix they need is in the copy
  they have.

  The count of fifteen was corrected in 2.4.4; this section originally said twelve.

### Changed
- **The release page now shows the write-up instead of a compare link.**
  `.github/workflows/release.yml` extracts release notes from the matching `CHANGELOG.md`
  section instead of generating them from commit messages. With this repository's bare
  `vX.Y.Z` commit subjects, `generate_release_notes` produced release pages containing
  nothing but a compare link (v2.4.1: 92 characters) while the changelog held the actual
  write-up. The extraction step fails the workflow on an empty result rather than
  publishing an empty release.
- **Local assistant configuration stays out of the repository.** `.gitignore` now covers
  `.claude/` and `CLAUDE.md`.

## [2.4.1] - 2026-07-16: The command substitution pitfall documented

Documentation-only release, prompted by a field incident in a downstream deployment: a
`log_warning` line inside a command-substituted function leaked into the captured value
and broke a `sed` expression during a real WAN outage.

### Added
- **Capturing the output of a function that logs no longer surprises the caller.**
  `docs/foundation/LOGGING.md` and `docs/TROUBLESHOOTING.md` document the
  command-substitution pitfall: with `LOG_TO_STDOUT=true`, which is the default, a `log_*`
  call inside a function captured via `$(...)` puts the log line into the captured value.
  The defect stays latent until the logging branch fires. The documented fix is
  `log_warning "..." >&2` in captured functions. The same pages now also state that the
  `:=` defaults are applied at source time, so an override has to be set before
  `logging.sh` is sourced.

## [2.4.0] - 2026-07-15: Libraries stop reaching into the caller shell

Three defects in this release share one cause: a sourced library reached into the state
of the shell that sourced it. One of them made systemd unable to stop a script the normal
way, one changed the caller's shell options behind its back, and one silently corrupted
level filtering when two of the toolkit's own libraries were loaded together.

### Fixed
- **Breaking:** **A script sourcing `logging.sh` no longer ignores SIGTERM and SIGINT.**
  The library installed an `INT TERM` trap that restored `ORIGINAL_PWD` without
  re-raising the signal, which made the sourcing script survive both. Under systemd,
  `systemctl stop` then escalates to SIGKILL after `TimeoutStopSec`. The trap is gone,
  and with it the `ORIGINAL_PWD` machinery: the library only changes directory in
  subshells, so the caller's working directory never needs restoring.
- **`ERROR` and `CRITICAL` messages are logged regardless of `LOG_LEVEL`.** Raising
  `LOG_LEVEL` past `ERROR` used to suppress them along with everything else, which meant
  a quieter log level could hide the failures it was least meant to hide. The level check
  in `log_structured()` no longer applies to those two levels.
- **Exported log functions work in a fresh child shell.** `get_log_level_value` and
  `log_info_structured` were missing from the `export -f` lists in `logging.sh`, so
  `bash -c` and `xargs bash` callers hit "command not found"; the configuration variables
  the functions read are now exported as well. Metrics are skipped in a child shell,
  because an associative array cannot be exported.
- **A log call with an unquoted empty variable no longer kills a `set -u` caller.**
  `log_info $empty_var` used to abort. In the same pass, a log line with no context fields
  stopped ending in a trailing space, and `log_to_journald_legacy()` closes stdin the way
  the structured variant does, which prevents a journald hang.
- **`log_warning()` in `simple-logging.sh` is no longer swallowed at INFO level.**
  `WARNING` did not map to the `WARN` level value in `get_log_level_value()`, so the call
  was filtered out. The library is v1.2.0 as of this release. Its log file is now created
  with mode `600` instead of being chmod'ed only when it already existed, and its `logger`
  calls close stdin.
- **Sourcing a library no longer changes the caller's shell options.**
  `src/foundation/simple-logging.sh` (v1.2.0), `src/foundation/secure-file-utils.sh`
  (v1.1.0) and `src/monitoring/smart-alerts.sh` (v2.1.0) each carried a file-scope
  `set -uo pipefail` that took effect in the sourcing shell. With these three removed, no
  library in the toolkit sets file-scope shell flags. `docs/ARCHITECTURE.md`, section
  "Error Handling Philosophy", now states that libraries set no file-scope flags and are
  written to be `set -u` clean.

  The attribution "all three foundation libraries" was corrected in 2.4.4: two of the
  three were foundation libraries, the third was a monitoring library.
- **Loading `logging.sh` and `simple-logging.sh` together no longer corrupts level
  filtering.** Both defined `get_log_level_value()` with incompatible level scales, and
  the last definition won. The `simple-logging.sh` one is now
  `_slog_get_log_level_value()`.

### Added
- **Loading both logging libraries in one shell produces a warning on stderr.** They
  define the same `log_*` names with different semantics, and the one sourced last wins.
  The warning does not prevent the load; it names the collision so the caller can decide.

### Upgrade notes

If a script relied on `logging.sh` absorbing SIGTERM or SIGINT, it now receives both.
Install your own trap if that behaviour was wanted. `ORIGINAL_PWD` is no longer defined by
the library; a script reading that variable has to set it itself.

## [2.3.0] - 2026-06-15: Retry primitives and a test suite

Feature release. The toolkit gained retry primitives and, for the first time, a test suite
that runs in CI.

### Added
- **A script can retry a flaky command without writing its own backoff loop.**
  `src/utilities/retry.sh` provides `calculate_backoff()`, which grows the delay as
  `RETRY_BASE_DELAY * 2^attempt`, caps it at `RETRY_MAX_DELAY` and adds up to
  `RETRY_JITTER` seconds of jitter. The doubling uses a bounded loop rather than the `**`
  operator, so a large attempt number cannot overflow into a negative delay. Defaults are
  `RETRY_BASE_DELAY=1`, `RETRY_MAX_DELAY=60` and `RETRY_JITTER=0`, which means jitter is
  off unless asked for. `retry_with_backoff()` wraps a command in a bounded retry and
  propagates the command's own exit code, so the caller still sees why it failed.
  `logging.sh` is used when it is loaded and a plain `echo` fallback when it is not.
- **A worked example of a daemon that restarts itself.**
  `examples/07-self-healing-daemon.sh` combines retry, logging, the single-instance lock
  from secure-file-utils and alerting, with an optional precondition gate.
- **`docs/utilities/RETRY.md`** with the API reference, the configuration variables and
  usage patterns.
- **Library changes are covered by tests.** `tests/` holds a dependency-free suite in pure
  Bash with no `bats`: `tests/lib/assert.sh` for the helpers, `tests/test-retry.sh` for
  the retry unit tests, `tests/smoke-examples.sh` which runs the examples that need no
  external dependencies, and `tests/run-all.sh` as the runner.

### Changed
- **One CI workflow instead of two.** `.github/workflows/lint.yml` was folded into
  `ci.yml`, which now runs ShellCheck, a Bash syntax check and the test suite, and covers
  `tests/` as well. The CI badge in `README.md` points at `ci.yml`.

## [2.2.0] - 2026-04-20: An unwritable log file no longer aborts the caller

A caller running under `set -euo pipefail` could be aborted by its own logging: when the
log file was missing or not writable, every `simple-logging.sh` function returned 1, and
the shell treated that as a failed command.

### Fixed
- **A log file that cannot be written no longer aborts the calling script.**
  `log_info`, `log_success`, `log_error`, `log_warning` and `log_debug` in
  `src/foundation/simple-logging.sh` return 0 in that case and keep writing the warning to
  stderr. Logging is best effort; the caller decides what is fatal.

## [2.1.0] - 2026-02-27: RFC 5424 level names throughout

The 2.0.0 release introduced NOTICE and called itself RFC 5424 aligned, but kept the
abbreviated level name `WARN` in the constant, the function names and the level string
written into each log line. This release completes that rename.

### Changed
- **Breaking:** **`log_warn()` and `log_warn_structured()` no longer exist.** They were
  renamed to `log_warning()` and `log_warning_structured()` in
  `src/foundation/logging.sh` with no alias left behind, so a call to the old name fails
  with "command not found". The aliases `warn()` and `warning()` were kept and now point
  at `log_warning()`.
- **Breaking:** **The level string in every log line changed from `WARN` to `WARNING`.**
  Any log parser, `grep` pattern or journald filter matching on `WARN` as a whole word
  stops matching. `WARN` is still accepted as an *input* value for `LOG_LEVEL` and in
  `get_log_level_value()`; only the emitted string changed.
- **Breaking:** **The constant `LOG_LEVEL_WARN` was renamed to `LOG_LEVEL_WARNING`.**
  A script comparing against the old constant reads an empty value under `set -u` and
  aborts.
- Version references were updated across the documentation, the examples and `install.sh`
  to match.

### Upgrade notes

Three renames, all mechanical:

```bash
# 1. Call sites
log_warn "..."             ->  log_warning "..."
log_warn_structured "..."  ->  log_warning_structured "..."

# 2. Anything matching on the emitted level string
grep 'WARN'                ->  grep 'WARNING'

# 3. Numeric comparisons against the constant
$LOG_LEVEL_WARN            ->  $LOG_LEVEL_WARNING
```

`LOG_LEVEL=WARN` in the environment keeps working; the input side accepts both spellings.

This section was rewritten in 2.4.4. As published in February 2026 it described only the
documentation updates and did not mention that the three renames above had shipped.

## [2.0.0] - 2026-02-24: Webhook alerts and a six level logger

Alerting moved off Telegram and onto a generic webhook, and the logger gained the NOTICE
level that RFC 5424 defines between INFO and WARNING. Both are breaking, and both are
listed first in their section.

### Changed
- **Breaking:** **Alerts are delivered to a webhook, not to Telegram.**
  `src/monitoring/alerts.sh` no longer reads `TELEGRAM_BOT_TOKEN` or `TELEGRAM_CHAT_ID`.
  The endpoint is `ALERT_WEBHOOK_URL`, which is required; without it `send_alert()` logs
  "ALERT_WEBHOOK_URL not configured" and returns without sending. `ALERT_WEBHOOK_CACERT`
  takes a CA certificate path for a self-signed TLS endpoint and is optional. Mattermost,
  Slack and Discord all accept the payload.
- **Breaking:** **`send_telegram_alert()` was removed.** `send_alert()` is the public API.
  Severity and emoji are derived from the alert type name by `_derive_severity()`, so the
  third argument is gone.
- **Breaking:** **`TELEGRAM_PREFIX` is now `ALERTS_PREFIX`,** default `[System]`.
- **Breaking:** **The numeric log levels shifted by one** to make room for NOTICE:
  `WARN=3`, `ERROR=4`, `CRITICAL=5`, previously 2, 3 and 4. String comparisons are
  unaffected.
- `log_success()` and `success()` in `logging.sh` are deprecated aliases for
  `log_notice()`; they mapped to `log_info()` before.
- `send_recovery_alert()`, and `_sa_send_immediate_alert()`, `_sa_send_pending_alert()`
  and `sa_register_recovery()` in `smart-alerts.sh`, all call `send_alert()` now.
  `sa_register_recovery()` passes the `_RECOVERED` suffix.

### Added
- **A level between INFO and WARN, for events worth noticing but not worth warning
  about.** `LOG_LEVEL_NOTICE=2` in `logging.sh`, with the `log_notice()` wrapper, the
  `notice()` alias, `log_notice_structured()` for the journald fields, and a
  `notice_count` entry in `SCRIPT_METRICS`.
- **Log lines carry the environment they were written in.** `detect_environment()` derives
  prod, dev or test from the hostname and `ENV`, and populates `SCRIPT_ENV` when the
  library is loaded.

### Upgrade notes

**alerts.sh:**

```bash
# Before (v1.x)
export TELEGRAM_BOT_TOKEN="123:abc"
export TELEGRAM_CHAT_ID="-1234"
export TELEGRAM_PREFIX="[MyApp]"
send_telegram_alert "backup_failed" "Disk full" "<emoji>"

# After (v2.0.0)
export ALERT_WEBHOOK_URL="https://mattermost.example/hooks/TOKEN"
export ALERTS_PREFIX="[MyApp]"
send_alert "BACKUP_FAILED" "Disk full"
# emoji and severity are derived from the alert type name
```

**logging.sh**, only if you compare `LOG_LEVEL` numerically:

```bash
# Before: WARN=2, ERROR=3, CRITICAL=4
# After:  WARN=3, ERROR=4, CRITICAL=5
```

## [1.2.2] - 2026-01-21: Documentation in every library directory

Documentation release. Someone landing in `src/` or in one of its subdirectories had no
entry point there and had to go back to the top-level `README.md` to find out what the
libraries do.

### Added
- **Every library directory explains itself.** `src/README.md`,
  `src/foundation/README.md`, `src/monitoring/README.md` and `src/utilities/README.md`
  were added, covering the libraries in their directory with usage examples.
- **`docs/README.md` and `docs/SETUP.md` open with a TL;DR,** and `docs/README.md` and
  `examples/README.md` end with a "See Also" section, so a reader can move between the
  documents without going through the root.
- **`README.md` says how to contribute and where to get help,** through a Contributing and
  a Support section.

### Changed
- **`install.sh` says what it is doing and stops early when a prerequisite is missing.**
  It checks its required commands with `command -v` before touching anything, prints
  colour-coded progress, and carries an SPDX license identifier.

This section was written in 2.4.4 from the tag annotation and the `v1.2.0..v1.2.2` diff.
The release had been published without one.

## [1.2.0] - 2026-01-21: Installer and community files

The repository had the libraries but not the scaffolding an outside contributor expects:
no installer, no contribution guide, no way to report a vulnerability privately.

### Added
- **The toolkit installs into a user's home without root.** `install.sh` sets up the
  libraries for a per-user installation.
- **`CONTRIBUTING.md`** with the development workflow, **`SECURITY.md`** with the
  vulnerability reporting process, and GitHub templates for bug reports, feature requests
  and pull requests, plus an issue config that routes contributors to the right place.

### Changed
- `README.md` went from four badges to seven, adding ShellCheck, Release and Maintained.

## [1.0.0] - 2026-01-20: Nine libraries extracted into a toolkit

Initial release. Nine Bash libraries extracted from a production server repository, with
documentation and a linting pipeline.

### Added
- **Foundation libraries:** `logging.sh`, `simple-logging.sh`, `secure-file-utils.sh` and
  `error-handling.sh` under `src/foundation/`.
- **Monitoring libraries:** `alerts.sh` and `smart-alerts.sh` under `src/monitoring/`.
- **Utility libraries:** `device-detection.sh`, `path-calculator.sh` and
  `backup-safety.sh` under `src/utilities/`.
- Six example scripts under `examples/` and twelve documents under `docs/`.
- A CI pipeline running ShellCheck over the libraries
  (`.github/workflows/lint.yml`).

[Unreleased]: https://github.com/fidpa/bash-production-toolkit/compare/v4.0.2...HEAD
[4.0.2]: https://github.com/fidpa/bash-production-toolkit/compare/v4.0.1...v4.0.2
[4.0.1]: https://github.com/fidpa/bash-production-toolkit/compare/v4.0.0...v4.0.1
[4.0.0]: https://github.com/fidpa/bash-production-toolkit/compare/v3.0.0...v4.0.0
[3.0.0]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.9...v3.0.0
[2.4.9]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.8...v2.4.9
[2.4.8]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.7...v2.4.8
[2.4.7]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.6...v2.4.7
[2.4.6]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.5...v2.4.6
[2.4.5]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.4...v2.4.5
[2.4.4]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.3...v2.4.4
[2.4.3]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.2...v2.4.3
[2.4.2]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.1...v2.4.2
[2.4.1]: https://github.com/fidpa/bash-production-toolkit/compare/v2.4.0...v2.4.1
[2.4.0]: https://github.com/fidpa/bash-production-toolkit/compare/v2.3.0...v2.4.0
[2.3.0]: https://github.com/fidpa/bash-production-toolkit/compare/v2.2.0...v2.3.0
[2.2.0]: https://github.com/fidpa/bash-production-toolkit/compare/v2.1.0...v2.2.0
[2.1.0]: https://github.com/fidpa/bash-production-toolkit/compare/v2.0.0...v2.1.0
[2.0.0]: https://github.com/fidpa/bash-production-toolkit/compare/v1.2.0...v2.0.0
[1.2.2]: https://github.com/fidpa/bash-production-toolkit/compare/v1.2.0...v1.2.2
[1.2.0]: https://github.com/fidpa/bash-production-toolkit/compare/v1.0.0...v1.2.0
[1.0.0]: https://github.com/fidpa/bash-production-toolkit/releases/tag/v1.0.0
