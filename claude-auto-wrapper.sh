#!/usr/bin/env bash
# claude-auto — Wrapper for Claude Code that auto-resumes on rate limits
# Usage: claude-auto [claude args...]
#        claude-auto -p "prompt" [args...]   (print mode — transparent retry)
#        claude-auto --dry-run               (simulate rate limit detection)
#        claude-auto --test-notify           (test desktop notifications)
#        claude-auto --status                (show active tmux sessions)
#        claude-auto --health                (health report with event history)

set -euo pipefail

# ─── Paths ───────────────────────────────────────────────────────────────────

CONF_DIR="$HOME/.claude-auto"
CONF_FILE="$CONF_DIR/claude-auto.conf"
LOG_DIR="$CONF_DIR/logs"

# ─── Defaults (overridden by conf) ──────────────────────────────────────────

MAX_RETRIES=3
DEFAULT_WAIT=7200
WAIT_BUFFER=60
MAX_WAIT=43200
MIN_WAIT=300
NOTIFICATIONS=true
LOG_RETENTION=10
TMUX_PREFIX="claude-auto"
CONTEXT_WARN_THRESHOLD=85
CONTEXT_CRITICAL_THRESHOLD=95
CONTEXT_ACTION=notify

# ─── Resolve real claude binary (avoid alias loop) ─────────────────────────

resolve_claude_bin() {
    local bin
    # Try command -v first (works if alias hasn't loaded yet)
    bin=$(command -v claude 2>/dev/null) || true
    # If it resolves to ourselves (claude-auto), find the real one
    if [[ -z "$bin" || "$bin" == *claude-auto* ]]; then
        bin=$(which -a claude 2>/dev/null | grep -v claude-auto | head -1) || true
    fi
    # Final fallback to known install location
    if [[ -z "$bin" || "$bin" == *claude-auto* ]]; then
        bin="$HOME/.local/bin/claude"
    fi
    if [[ ! -x "$bin" ]]; then
        echo "ERROR: Cannot find real claude binary. Looked at: $bin" >&2
        exit 1
    fi
    echo "$bin"
}

CLAUDE_BIN=$(resolve_claude_bin)

# ─── Rate limit patterns ────────────────────────────────────────────────────

RATE_LIMIT_PATTERNS=(
    '[Rr]ate.limit'
    '[Uu]sage.limit'
    '[Uu]tilization'
    '[Tt]ry again in'
    '[Rr]esets? (at|in)'
    '[Cc]apacity'
    'hit your limit'
    'not available'
    'overloaded'
)

# Claude output indicators — if a rate limit pattern matches but NONE of these
# are present in the same chunk, it's likely user text, not a Claude rate limit.
CLAUDE_OUTPUT_INDICATORS=(
    '[Rr]esets? [0-9]'
    '[Rr]esets? (at|in)'
    '[Tt]ry again in [0-9]'
    'hit your limit'
    'You.ve hit your'
    'rate-limit-options'
    '[Ll]imit.*[Rr]esets'
    '[Rr]esets? [0-9]+(am|pm|AM|PM)'
    '[Uu]tilization.*[Rr]esets'
    '[Oo]verloaded.*([Tt]ry|[Rr]etry|later)'
)

# ─── Load config ────────────────────────────────────────────────────────────

load_config() {
    if [[ -f "$CONF_FILE" ]]; then
        # Source only lines that look like KEY=value (safe subset)
        while IFS='=' read -r key value; do
            key="${key## }"
            key="${key%% }"
            [[ -z "$key" || "$key" == \#* ]] && continue
            value="${value## }"
            value="${value%% }"
            # Remove surrounding quotes if present
            value="${value#\"}"
            value="${value%\"}"
            case "$key" in
                MAX_RETRIES)    MAX_RETRIES="$value" ;;
                DEFAULT_WAIT)   DEFAULT_WAIT="$value" ;;
                WAIT_BUFFER)    WAIT_BUFFER="$value" ;;
                MAX_WAIT)       MAX_WAIT="$value" ;;
                MIN_WAIT)       MIN_WAIT="$value" ;;
                NOTIFICATIONS)  NOTIFICATIONS="$value" ;;
                LOG_RETENTION)  LOG_RETENTION="$value" ;;
                TMUX_PREFIX)    TMUX_PREFIX="$value" ;;
                CONTEXT_WARN_THRESHOLD)     CONTEXT_WARN_THRESHOLD="$value" ;;
                CONTEXT_CRITICAL_THRESHOLD) CONTEXT_CRITICAL_THRESHOLD="$value" ;;
                CONTEXT_ACTION)             CONTEXT_ACTION="$value" ;;
            esac
        done < "$CONF_FILE"
    fi
}

# ─── Helpers ─────────────────────────────────────────────────────────────────

log() {
    local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    echo "$msg" >> "$SESSION_LOG" 2>/dev/null || true
    echo "$msg" >&2
}

notify() {
    local title="$1"
    local body="$2"
    if [[ "$NOTIFICATIONS" == "true" ]] && command -v notify-send &>/dev/null; then
        notify-send -u normal -t 10000 "$title" "$body" 2>/dev/null || true
    fi
    log "NOTIFY: $title — $body"
}

# Check if text matches a rate limit pattern AND looks like Claude output.
# Prevents false positives from user messages that mention "rate limit" etc.
matches_rate_limit() {
    local text="$1"
    local matched_pattern=false

    for pattern in "${RATE_LIMIT_PATTERNS[@]}"; do
        if echo "$text" | grep -qE "$pattern"; then
            matched_pattern=true
            break
        fi
    done

    if ! $matched_pattern; then
        return 1
    fi

    # Require at least one Claude output indicator to confirm it's a real rate limit
    for indicator in "${CLAUDE_OUTPUT_INDICATORS[@]}"; do
        if echo "$text" | grep -qE "$indicator"; then
            return 0
        fi
    done

    # Pattern matched but no Claude indicator — likely user text, skip it
    return 1
}

# Parse wait time from a rate-limit message. Returns seconds.
parse_wait_time() {
    local msg="$1"
    local seconds=0

    # Pattern: "in X hour(s) Y minute(s)" or "in X hours" or "in X minutes"
    if [[ "$msg" =~ ([0-9]+)[[:space:]]*(hours?|hrs?) ]]; then
        seconds=$(( ${BASH_REMATCH[1]} * 3600 ))
    fi
    if [[ "$msg" =~ ([0-9]+)[[:space:]]*(minutes?|mins?) ]]; then
        seconds=$(( seconds + ${BASH_REMATCH[1]} * 60 ))
    fi
    if [[ "$msg" =~ ([0-9]+)[[:space:]]*(seconds?|secs?) ]]; then
        seconds=$(( seconds + ${BASH_REMATCH[1]} ))
    fi

    # Pattern: "resets at 9pm" or "resets at 9:30pm" or "resets at 21:00"
    if (( seconds == 0 )); then
        local time_match=""
        local tz_match=""

        # Convert to lowercase for case-insensitive matching
        local lmsg="${msg,,}"

        # Try to extract time like "9pm", "9:30pm", "21:00"
        if [[ "$lmsg" =~ (resets?|try)[[:space:]]*(at|in)?[[:space:]]*([0-9]{1,2}(:[0-9]{2})?[[:space:]]*(am|pm)) ]]; then
            time_match="${BASH_REMATCH[3]}"
        elif [[ "$lmsg" =~ (resets?|try)[[:space:]]*(at|in)?[[:space:]]*([0-9]{1,2}:[0-9]{2}) ]]; then
            time_match="${BASH_REMATCH[3]}"
        fi

        # Try to extract timezone like "(America/Phoenix)" or "America/Phoenix"
        if [[ "$msg" =~ \(?([A-Z][a-z]+/[A-Za-z_]+)\)? ]]; then
            tz_match="${BASH_REMATCH[1]}"
        fi

        if [[ -n "$time_match" ]]; then
            local target_epoch
            if [[ -n "$tz_match" ]]; then
                target_epoch=$(TZ="$tz_match" date -d "$time_match" +%s 2>/dev/null) || true
            else
                target_epoch=$(date -d "$time_match" +%s 2>/dev/null) || true
            fi

            if [[ -n "$target_epoch" ]]; then
                local now_epoch
                now_epoch=$(date +%s)
                seconds=$(( target_epoch - now_epoch ))
                # If negative, assume it means tomorrow
                if (( seconds < 0 )); then
                    seconds=$(( seconds + 86400 ))
                fi
            fi
        fi
    fi

    # Fallback to default if we couldn't parse anything
    if (( seconds <= 0 )); then
        seconds=$DEFAULT_WAIT
        log "PARSE: Could not parse wait time, using default ${DEFAULT_WAIT}s"
    fi

    # Apply floor and cap
    if (( seconds < MIN_WAIT )); then
        log "PARSE: Wait time ${seconds}s below minimum, using ${MIN_WAIT}s"
        seconds=$MIN_WAIT
    fi
    if (( seconds > MAX_WAIT )); then
        log "PARSE: Wait time ${seconds}s exceeds maximum ${MAX_WAIT}s — aborting"
        echo "-1"
        return
    fi

    # Add buffer
    seconds=$(( seconds + WAIT_BUFFER ))
    echo "$seconds"
}

# Format seconds as human-readable
format_duration() {
    local total="$1"
    local h=$(( total / 3600 ))
    local m=$(( (total % 3600) / 60 ))
    local s=$(( total % 60 ))
    if (( h > 0 )); then
        printf "%dh %dm %ds" "$h" "$m" "$s"
    elif (( m > 0 )); then
        printf "%dm %ds" "$m" "$s"
    else
        printf "%ds" "$s"
    fi
}

# Rotate logs — keep only LOG_RETENTION most recent of each type
rotate_logs() {
    # Rotate session control logs (YYYYMMDD-HHMMSS.log)
    local control_logs
    control_logs=$(find "$LOG_DIR" -maxdepth 1 -name '*.log' ! -name '*-output.log' -type f 2>/dev/null | wc -l)
    if (( control_logs > LOG_RETENTION )); then
        local to_remove=$(( control_logs - LOG_RETENTION ))
        find "$LOG_DIR" -maxdepth 1 -name '*.log' ! -name '*-output.log' -type f -printf '%T+ %p\n' 2>/dev/null \
            | sort | head -n "$to_remove" | awk '{print $2}' \
            | xargs rm -f 2>/dev/null || true
    fi

    # Rotate capture logs (YYYYMMDD-HHMMSS-output.log) — these can be large
    local capture_logs
    capture_logs=$(find "$LOG_DIR" -maxdepth 1 -name '*-output.log' -type f 2>/dev/null | wc -l)
    if (( capture_logs > LOG_RETENTION )); then
        local to_remove=$(( capture_logs - LOG_RETENTION ))
        find "$LOG_DIR" -maxdepth 1 -name '*-output.log' -type f -printf '%T+ %p\n' 2>/dev/null \
            | sort | head -n "$to_remove" | awk '{print $2}' \
            | xargs rm -f 2>/dev/null || true
    fi
}

# ─── Persistent Wake-Up Scheduling ──────────────────────────────────────────

# Schedule a persistent resume command that survives process/terminal death.
# Uses systemd-run (best), at (good), or nohup sleep (fallback).
# Args: $1=session_name, $2=wait_seconds
schedule_persistent_resume() {
    local session_name="$1"
    local wait_secs="$2"
    local resume_cmd="tmux send-keys -t '$session_name' Escape; sleep 1; tmux send-keys -t '$session_name' Escape; sleep 2; tmux send-keys -t '$session_name' '$CLAUDE_BIN --continue' Enter"
    # Embed session name in unit so cancel can scope to this session only
    local unit_name="claude-auto-resume-${session_name}-$(date +%s)"

    # Try systemd-run --user (survives terminal close and WSL restart)
    if command -v systemd-run &>/dev/null; then
        if systemd-run --user --on-active="${wait_secs}s" \
            --unit="$unit_name" --description="claude-auto resume" \
            bash -c "$resume_cmd" 2>/dev/null; then
            log "SCHEDULE: Persistent resume via systemd timer ($unit_name) in $(format_duration "$wait_secs")"
            return 0
        fi
    fi

    # Fallback: at command
    if command -v at &>/dev/null; then
        if echo "$resume_cmd" | at "now + $((wait_secs / 60)) minutes" 2>/dev/null; then
            log "SCHEDULE: Persistent resume via at job in $(format_duration "$wait_secs")"
            return 0
        fi
    fi

    # Last resort: nohup sleep in background (survives terminal close, not reboot)
    nohup bash -c "sleep $wait_secs && $resume_cmd" >> "$SESSION_LOG" 2>&1 &
    disown
    log "SCHEDULE: Persistent resume via nohup sleep (PID $!) in $(format_duration "$wait_secs")"
    return 0
}

# Cancel any pending persistent resume for a specific session (not all sessions)
cancel_persistent_resume() {
    local session_name="$1"
    # Only cancel systemd timers that match THIS session's name
    local units
    units=$(systemctl --user list-timers --all --no-legend 2>/dev/null \
        | grep "claude-auto-resume-${session_name}" | awk '{print $NF}') || true
    for unit in $units; do
        systemctl --user stop "$unit" 2>/dev/null || true
        log "SCHEDULE: Cancelled systemd timer $unit"
    done
}

# ─── Stale Session Cleanup ──────────────────────────────────────────────────

# Remove claude-auto tmux sessions where the inner process has exited.
# Called once on startup to prevent session accumulation.
cleanup_stale_sessions() {
    local cleaned=0
    while IFS= read -r session; do
        local name
        name=$(echo "$session" | cut -d: -f1)
        [[ "$name" == *"$TMUX_PREFIX"* ]] || continue

        # Check if any pane in this session still has a running process
        local pane_count active_panes
        pane_count=$(tmux list-panes -t "$name" -F '#{pane_pid}' 2>/dev/null | wc -l) || continue
        active_panes=0
        while IFS= read -r pid; do
            # Check if the pane's process tree has a real command (not just shell idle)
            if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
                # Check if any child of this pane is still doing work
                local children
                children=$(pgrep -P "$pid" 2>/dev/null | wc -l) || children=0
                if (( children > 0 )); then
                    active_panes=$(( active_panes + 1 ))
                fi
            fi
        done < <(tmux list-panes -t "$name" -F '#{pane_pid}' 2>/dev/null)

        if (( active_panes == 0 )); then
            tmux kill-session -t "$name" 2>/dev/null || true
            cleaned=$(( cleaned + 1 ))
        fi
    done < <(tmux list-sessions -F '#{session_name}' 2>/dev/null || true)

    if (( cleaned > 0 )); then
        log "CLEANUP: Removed $cleaned stale tmux session(s)"
    fi
}

# ─── Context Monitoring ──────────────────────────────────────────────────────

# Check context window status from side-channel file written by statusline.sh
# Returns: 0 = critical (>= CONTEXT_CRITICAL_THRESHOLD)
#          1 = ok (< CONTEXT_WARN_THRESHOLD)
#          2 = warn (>= CONTEXT_WARN_THRESHOLD)
check_context_status() {
    local sidechannel="$CONF_DIR/context-status.json"

    # No side-channel file means status line isn't running
    if [[ ! -f "$sidechannel" ]]; then
        return 1
    fi

    # Check freshness — ignore stale data (> 30s old)
    local file_age
    file_age=$(( $(date +%s) - $(stat -c%Y "$sidechannel" 2>/dev/null || echo 0) ))
    if (( file_age > 30 )); then
        return 1
    fi

    local used_pct
    used_pct=$(jq -r '.used_pct // 0' "$sidechannel" 2>/dev/null) || return 1

    if (( used_pct >= CONTEXT_CRITICAL_THRESHOLD )); then
        return 0
    elif (( used_pct >= CONTEXT_WARN_THRESHOLD )); then
        return 2
    fi
    return 1
}

# Handle context threshold actions in monitor loops
handle_context_check() {
    local mode="$1"    # "MONITOR" or "ATTACH"
    local target="$2"  # session name or pane target

    local ctx_status=0
    check_context_status || ctx_status=$?

    if (( ctx_status == 0 )); then
        # Critical — take action
        local used_pct
        used_pct=$(jq -r '.used_pct // 0' "$CONF_DIR/context-status.json" 2>/dev/null)
        log "$mode: Context CRITICAL at ${used_pct}% (threshold: ${CONTEXT_CRITICAL_THRESHOLD}%)"

        case "$CONTEXT_ACTION" in
            compact)
                log "$mode: Sending /compact to $target"
                # Dismiss any active interactive picker before sending /compact
                tmux send-keys -t "$target" Escape
                sleep 1
                tmux send-keys -t "$target" Escape
                sleep 1
                tmux send-keys -t "$target" "/compact" Enter
                notify "Claude Auto" "Context at ${used_pct}% — sent /compact"
                # Reset warn flag so we re-warn after compaction if needed
                rm -f "$CONF_DIR/.context-warned"
                ;;
            notify|*)
                notify "Claude Auto" "Context CRITICAL at ${used_pct}%! Consider /compact"
                ;;
        esac
    elif (( ctx_status == 2 )); then
        # Warn — notify once
        if [[ ! -f "$CONF_DIR/.context-warned" ]]; then
            local used_pct
            used_pct=$(jq -r '.used_pct // 0' "$CONF_DIR/context-status.json" 2>/dev/null)
            log "$mode: Context WARNING at ${used_pct}% (threshold: ${CONTEXT_WARN_THRESHOLD}%)"
            notify "Claude Auto" "Context at ${used_pct}% — approaching limit"
            touch "$CONF_DIR/.context-warned"
        fi
    fi
}

# ─── Print Mode ─────────────────────────────────────────────────────────────

run_print_mode() {
    local retries=0

    while (( retries <= MAX_RETRIES )); do
        log "PRINT: Running $CLAUDE_BIN $* (attempt $((retries + 1)))"

        local output
        local exit_code=0
        output=$("$CLAUDE_BIN" "$@" 2>&1) || exit_code=$?

        if matches_rate_limit "$output"; then
            retries=$(( retries + 1 ))
            log "PRINT: Rate limit detected (retry $retries/$MAX_RETRIES)"
            log "PRINT: Message: $(echo "$output" | grep -iE "$(IFS='|'; echo "${RATE_LIMIT_PATTERNS[*]}")" | head -3)"

            if (( retries > MAX_RETRIES )); then
                log "PRINT: Max retries ($MAX_RETRIES) exceeded. Giving up."
                notify "Claude Auto (print mode)" "Max retries exceeded after $MAX_RETRIES attempts."
                echo "$output"
                return 1
            fi

            local wait_secs
            wait_secs=$(parse_wait_time "$output")

            if [[ "$wait_secs" == "-1" ]]; then
                log "PRINT: Wait time exceeds maximum. Aborting."
                notify "Claude Auto (print mode)" "Wait time exceeds maximum cap. Aborting."
                echo "$output"
                return 1
            fi

            local human_wait
            human_wait=$(format_duration "$wait_secs")
            log "PRINT: Waiting $human_wait before retry..."
            notify "Claude Auto" "Rate limit hit. Retrying in $human_wait (attempt $retries/$MAX_RETRIES)"

            sleep "$wait_secs"
        else
            # Success — output result and exit
            echo "$output"
            return "$exit_code"
        fi
    done
}

# ─── Interactive Mode (tmux) ────────────────────────────────────────────────

run_interactive_mode() {
    local ts
    ts=$(date '+%Y%m%d-%H%M%S')
    local session_name="${TMUX_PREFIX}-${ts}"
    local capture_file="$LOG_DIR/${ts}-output.log"

    log "INTERACTIVE: Starting session $session_name"
    log "INTERACTIVE: Claude args: $*"
    log "INTERACTIVE: Output capture: $capture_file"

    touch "$capture_file"

    # Build the claude command with args (use resolved binary path)
    local claude_cmd="$CLAUDE_BIN"
    if [[ $# -gt 0 ]]; then
        # Properly quote arguments for passing into tmux
        local quoted_args=""
        for arg in "$@"; do
            quoted_args+=" $(printf '%q' "$arg")"
        done
        claude_cmd="${CLAUDE_BIN}${quoted_args}"
    fi

    # Create tmux session running claude with output capture via script
    tmux new-session -d -s "$session_name" -x 200 -y 50
    tmux send-keys -t "$session_name" "script -f -q '$capture_file' -c '$claude_cmd'; tmux wait-for -S '${session_name}-done'" Enter

    echo "Started tmux session: $session_name"
    echo "Attach with: tmux attach -t $session_name"
    echo "Log file: $SESSION_LOG"
    echo ""
    echo "Monitoring for rate limits in background..."

    # Background monitor with respawn loop — restarts if monitor crashes
    local respawn_count=0
    local max_respawns=3

    while (( respawn_count <= max_respawns )); do
        monitor_session "$session_name" "$capture_file" "$@" &
        local monitor_pid=$!

        # If we're in a terminal, attach to the tmux session (first iteration only)
        if [[ -t 0 && -t 1 ]] && (( respawn_count == 0 )); then
            tmux attach -t "$session_name" 2>/dev/null || true
        fi

        # Wait for monitor to finish
        wait "$monitor_pid" 2>/dev/null
        local exit_code=$?

        # If tmux session is gone, clean exit — no respawn needed
        if ! tmux has-session -t "$session_name" 2>/dev/null; then
            log "WATCHDOG: Session ended, monitor exiting cleanly"
            break
        fi

        # Session alive but monitor died — respawn
        respawn_count=$(( respawn_count + 1 ))
        if (( respawn_count > max_respawns )); then
            log "WATCHDOG: Max respawns ($max_respawns) reached. Giving up."
            notify "Claude Auto" "CRITICAL: Monitor failed to stay alive after $max_respawns respawns. Session: $session_name"
            break
        fi
        log "WATCHDOG: Monitor died (exit $exit_code), respawning ($respawn_count/$max_respawns)"
        notify "Claude Auto" "Monitor crashed, respawning ($respawn_count/$max_respawns). Session: $session_name"
        sleep $(( respawn_count * 5 ))
    done
}

monitor_session() {
    local session_name="$1"
    local capture_file="$2"
    shift 2
    local retries=0
    local last_size=0
    local last_rate_limit_ts=0

    while true; do
        # Check if tmux session still exists
        if ! tmux has-session -t "$session_name" 2>/dev/null; then
            log "MONITOR: tmux session $session_name ended"
            notify "Claude Auto" "Session $session_name complete."
            return 0
        fi

        # Check for new output
        if [[ -f "$capture_file" ]]; then
            local current_size
            current_size=$(stat -c%s "$capture_file" 2>/dev/null || echo "0")

            if (( current_size > last_size )); then
                # Read new content (tail from last position)
                local new_content
                new_content=$(tail -c +"$((last_size + 1))" "$capture_file" 2>/dev/null) || true
                last_size=$current_size

                # Strip ANSI escape codes for pattern matching
                local clean_content
                clean_content=$(echo "$new_content" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' 2>/dev/null) || clean_content="$new_content"

                if matches_rate_limit "$clean_content"; then
                    # Reset retry counter if >2h since last rate limit (time-separated events)
                    local now
                    now=$(date +%s)
                    if (( last_rate_limit_ts > 0 && (now - last_rate_limit_ts) > 7200 )); then
                        log "MONITOR: >2h since last rate limit, resetting retry counter (was $retries)"
                        retries=0
                    fi
                    last_rate_limit_ts=$now
                    retries=$(( retries + 1 ))
                    log "MONITOR: Rate limit detected! (retry $retries/$MAX_RETRIES)"
                    log "MONITOR: Matched text: $(echo "$clean_content" | grep -iE "$(IFS='|'; echo "${RATE_LIMIT_PATTERNS[*]}")" | head -3)"

                    if (( retries > MAX_RETRIES )); then
                        log "MONITOR: Max retries ($MAX_RETRIES) exceeded. Stopping."
                        notify "Claude Auto" "Max retries exceeded ($MAX_RETRIES). Session: $session_name"
                        return 1
                    fi

                    local wait_secs
                    wait_secs=$(parse_wait_time "$clean_content")

                    if [[ "$wait_secs" == "-1" ]]; then
                        log "MONITOR: Wait time exceeds maximum cap. Aborting."
                        notify "Claude Auto" "Wait time too long. Aborting. Session: $session_name"
                        return 1
                    fi

                    local human_wait
                    human_wait=$(format_duration "$wait_secs")
                    log "MONITOR: Waiting $human_wait before auto-resume..."
                    notify "Claude Auto" "Rate limit hit. Auto-resuming in $human_wait (attempt $retries/$MAX_RETRIES)"

                    # Schedule persistent fallback (survives if this process dies)
                    schedule_persistent_resume "$session_name" "$wait_secs"

                    sleep "$wait_secs"

                    # Check session is still alive after sleep
                    if ! tmux has-session -t "$session_name" 2>/dev/null; then
                        log "MONITOR: Session ended during wait. Done."
                        cancel_persistent_resume "$session_name"
                        return 0
                    fi

                    # Cancel the persistent fallback — we're alive and handling it
                    cancel_persistent_resume "$session_name"

                    # Dismiss any active interactive picker (e.g. /rate-limit-options)
                    # before sending the resume command
                    sleep 2
                    tmux send-keys -t "$session_name" Escape
                    sleep 1
                    tmux send-keys -t "$session_name" Escape
                    sleep 2

                    # Verify the prompt is ready (look for ❯ in last line)
                    local pane_line
                    pane_line=$(tmux capture-pane -t "$session_name" -p -S -1 2>/dev/null) || true
                    if echo "$pane_line" | grep -q '❯\|>\|⏵'; then
                        log "MONITOR: Prompt detected, sending resume"
                    else
                        log "MONITOR: WARNING — prompt not detected ('$pane_line'), sending resume anyway"
                    fi

                    log "MONITOR: Sending resume command ($CLAUDE_BIN --continue)"
                    tmux send-keys -t "$session_name" "$CLAUDE_BIN --continue" Enter

                    notify "Claude Auto" "Auto-resumed! Session: $session_name (attempt $retries/$MAX_RETRIES)"

                    # Verify Claude actually resumed by checking for new output
                    sleep 5
                    local verify_start verify_size
                    verify_start=$(date +%s)
                    verify_size=$(stat -c%s "$capture_file" 2>/dev/null || echo "0")
                    local resume_confirmed=false

                    while (( $(date +%s) - verify_start < 30 )); do
                        sleep 5
                        local check_size
                        check_size=$(stat -c%s "$capture_file" 2>/dev/null || echo "0")
                        if (( check_size > verify_size + 50 )); then
                            resume_confirmed=true
                            log "MONITOR: Resume verified — new output detected"
                            break
                        fi
                    done

                    if ! $resume_confirmed; then
                        log "MONITOR: WARNING — resume not confirmed (no new output after 30s)"
                        notify "Claude Auto" "Resume may have failed. Retrying. Session: $session_name"
                        # Retry: Escape + resume one more time
                        tmux send-keys -t "$session_name" Escape
                        sleep 1
                        tmux send-keys -t "$session_name" Escape
                        sleep 2
                        tmux send-keys -t "$session_name" "$CLAUDE_BIN --continue" Enter
                        log "MONITOR: Sent retry resume after verification failure"
                    fi

                    # Reset size tracking for fresh output
                    last_size=$(stat -c%s "$capture_file" 2>/dev/null || echo "0")
                fi
            fi
        fi

        # Check context window status (|| true: never kill monitor on context check failure)
        handle_context_check "MONITOR" "$session_name" || true

        # Poll interval
        sleep 5
    done
}

# ─── Dry Run Mode ───────────────────────────────────────────────────────────

run_dry_run() {
    echo "=== claude-auto dry run ==="
    echo ""

    local test_messages=(
        "You've hit your rate limit. Try again in 2 hours."
        "Usage limit reached. Resets at 9pm."
        "Rate limit exceeded. Try again in 30 minutes."
        "Utilization cap reached. Resets 9pm (America/Phoenix)"
        "The system is overloaded. Please try again later."
        "Some random normal output that should not trigger."
    )

    for msg in "${test_messages[@]}"; do
        echo "--- Testing: \"$msg\""
        if matches_rate_limit "$msg"; then
            echo "  ✓ MATCHED rate limit pattern"
            local wait
            wait=$(parse_wait_time "$msg")
            if [[ "$wait" == "-1" ]]; then
                echo "  ✗ Wait time exceeds maximum cap"
            else
                echo "  → Parsed wait: $(format_duration "$wait") (${wait}s including ${WAIT_BUFFER}s buffer)"
            fi
        else
            echo "  ✗ No match (would pass through)"
        fi
        echo ""
    done

    echo "=== Configuration ==="
    echo "  MAX_RETRIES:   $MAX_RETRIES"
    echo "  DEFAULT_WAIT:  $(format_duration $DEFAULT_WAIT)"
    echo "  WAIT_BUFFER:   ${WAIT_BUFFER}s"
    echo "  MAX_WAIT:      $(format_duration $MAX_WAIT)"
    echo "  MIN_WAIT:      $(format_duration $MIN_WAIT)"
    echo "  NOTIFICATIONS: $NOTIFICATIONS"
    echo "  LOG_RETENTION: $LOG_RETENTION"
    echo "  TMUX_PREFIX:   $TMUX_PREFIX"
    echo ""
    echo "=== Context monitoring ==="
    echo "  CONTEXT_WARN_THRESHOLD:     ${CONTEXT_WARN_THRESHOLD}%"
    echo "  CONTEXT_CRITICAL_THRESHOLD: ${CONTEXT_CRITICAL_THRESHOLD}%"
    echo "  CONTEXT_ACTION:             $CONTEXT_ACTION"
}

# ─── Status ──────────────────────────────────────────────────────────────────

show_status() {
    echo "=== claude-auto sessions ==="
    local found=false
    while IFS= read -r line; do
        if [[ "$line" == *"$TMUX_PREFIX"* ]]; then
            echo "  $line"
            found=true
        fi
    done < <(tmux list-sessions 2>/dev/null || true)

    if ! $found; then
        echo "  No active claude-auto sessions."
    fi

    echo ""
    echo "=== Context window ==="
    local ctx_file="$CONF_DIR/context-status.json"
    if [[ -f "$ctx_file" ]]; then
        local ctx_age
        ctx_age=$(( $(date +%s) - $(stat -c%Y "$ctx_file" 2>/dev/null || echo 0) ))
        local used_pct remaining_pct session_id
        used_pct=$(jq -r '.used_pct // "?"' "$ctx_file" 2>/dev/null)
        remaining_pct=$(jq -r '.remaining_pct // "?"' "$ctx_file" 2>/dev/null)
        session_id=$(jq -r '.session_id // "?"' "$ctx_file" 2>/dev/null)
        echo "  Used: ${used_pct}%  Remaining: ${remaining_pct}%  Session: ${session_id:0:12}"
        if (( ctx_age > 30 )); then
            echo "  (stale — ${ctx_age}s ago)"
        else
            echo "  (fresh — ${ctx_age}s ago)"
        fi
    else
        echo "  No context data (status line not active)"
    fi

    local compact_file="$CONF_DIR/last-compact-time"
    if [[ -f "$compact_file" ]]; then
        echo "  Last compaction: $(cat "$compact_file")"
    fi

    echo ""
    echo "=== Recent logs ==="
    ls -1t "$LOG_DIR"/*.log 2>/dev/null | head -5 | while read -r f; do
        echo "  $(basename "$f")  ($(wc -l < "$f") lines)"
    done
    if ! ls "$LOG_DIR"/*.log &>/dev/null; then
        echo "  No logs yet."
    fi
}

# ─── Health Check ────────────────────────────────────────────────────────────

show_health() {
    echo "=== claude-auto health report ==="
    echo ""

    # Gather all session control logs (not output logs)
    local log_files
    log_files=$(find "$LOG_DIR" -maxdepth 1 -name '*.log' ! -name '*-output.log' -type f 2>/dev/null | sort -r)

    if [[ -z "$log_files" ]]; then
        echo "  No session logs found. Nothing to report."
        return 0
    fi

    local total_sessions=0
    local total_rate_limits=0
    local total_resumes_sent=0
    local total_resumes_verified=0
    local total_resumes_failed=0
    local total_watchdog_respawns=0
    local total_retry_resets=0
    local total_aborts=0
    local total_false_positives=0

    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        total_sessions=$(( total_sessions + 1 ))
        local content
        content=$(cat "$f" 2>/dev/null) || continue

        total_rate_limits=$(( total_rate_limits + $(echo "$content" | grep -c "Rate limit detected" || true) ))
        total_resumes_sent=$(( total_resumes_sent + $(echo "$content" | grep -c "Sending resume command" || true) ))
        total_resumes_verified=$(( total_resumes_verified + $(echo "$content" | grep -c "Resume verified" || true) ))
        total_resumes_failed=$(( total_resumes_failed + $(echo "$content" | grep -c "resume not confirmed" || true) ))
        total_watchdog_respawns=$(( total_watchdog_respawns + $(echo "$content" | grep -c "WATCHDOG.*respawning" || true) ))
        total_retry_resets=$(( total_retry_resets + $(echo "$content" | grep -c "resetting retry counter" || true) ))
        total_aborts=$(( total_aborts + $(echo "$content" | grep -c "Aborting\|Max retries\|Max respawns" || true) ))
    done <<< "$log_files"

    # Calculate success rate
    local resume_success_pct="N/A"
    if (( total_resumes_sent > 0 )); then
        if (( total_resumes_verified > 0 )); then
            resume_success_pct="$(( total_resumes_verified * 100 / total_resumes_sent ))%"
        elif (( total_resumes_failed == 0 )); then
            # Pre-Sprint 2 logs: no verification data yet
            resume_success_pct="unknown (pre-verification)"
        else
            resume_success_pct="$(( (total_resumes_sent - total_resumes_failed) * 100 / total_resumes_sent ))%"
        fi
    fi

    # Overall health grade
    local grade="A"
    local grade_reason="all systems nominal"
    if (( total_aborts > 2 )); then
        grade="D"; grade_reason="$total_aborts aborts — sessions dying frequently"
    elif (( total_watchdog_respawns > 2 )); then
        grade="C"; grade_reason="$total_watchdog_respawns watchdog respawns — monitor instability"
    elif (( total_resumes_failed > 1 )); then
        grade="C"; grade_reason="$total_resumes_failed resume verification failures"
    elif (( total_aborts > 0 )); then
        grade="B"; grade_reason="$total_aborts abort(s) — check logs"
    elif (( total_resumes_failed > 0 )); then
        grade="B"; grade_reason="$total_resumes_failed resume verification failure(s)"
    fi

    echo "  Grade: $grade — $grade_reason"
    echo ""
    echo "  Sessions tracked:     $total_sessions"
    echo "  Rate limits detected: $total_rate_limits"
    echo "  Resumes sent:         $total_resumes_sent"
    echo "  Resumes verified:     $total_resumes_verified"
    echo "  Resume failures:      $total_resumes_failed"
    echo "  Watchdog respawns:    $total_watchdog_respawns"
    echo "  Retry counter resets: $total_retry_resets"
    echo "  Aborts (gave up):     $total_aborts"
    echo "  Resume success rate:  $resume_success_pct"
    echo ""

    # Active session check
    local active_sessions
    active_sessions=$(tmux list-sessions 2>/dev/null | grep -c "$TMUX_PREFIX" || true)
    echo "  Active sessions now:  $active_sessions"

    # Check for sessions without active log writes (stale detection)
    local stale_sessions=0
    local stale_list=""
    while IFS= read -r sess_name; do
        [[ -z "$sess_name" ]] && continue
        # Extract session ID from name (e.g., claude-auto-20260403-164219 -> 20260403-164219)
        local sid="${sess_name#${TMUX_PREFIX}-}"
        local log_file="$LOG_DIR/${sid}.log"
        if [[ -f "$log_file" ]]; then
            local log_age
            log_age=$(( $(date +%s) - $(stat -c%Y "$log_file" 2>/dev/null || echo 0) ))
            # If log hasn't been written in >10 minutes and session is alive, monitor may be dead
            if (( log_age > 600 )); then
                stale_sessions=$(( stale_sessions + 1 ))
                stale_list+="    $sess_name (log stale ${log_age}s)\n"
            fi
        else
            # No log file at all — session was likely started manually
            stale_sessions=$(( stale_sessions + 1 ))
            stale_list+="    $sess_name (no monitor log)\n"
        fi
    done < <(tmux list-sessions -F '#{session_name}' 2>/dev/null | grep "$TMUX_PREFIX" || true)

    if (( active_sessions > 0 )); then
        if (( stale_sessions > 0 )); then
            echo "  WARNING: $stale_sessions session(s) may lack active monitoring:"
            echo -e "$stale_list"
        else
            echo "  All active sessions have recent log activity"
        fi
    fi

    # Disk usage for logs
    local log_size
    log_size=$(du -sh "$LOG_DIR" 2>/dev/null | awk '{print $1}')
    echo "  Log directory size:   ${log_size:-unknown}"
    echo ""

    # Recent events (last 8 significant events from control logs only)
    echo "  === Recent events ==="
    local control_logs
    control_logs=$(find "$LOG_DIR" -maxdepth 1 -name '*.log' ! -name '*-output.log' -type f 2>/dev/null)
    local event_count=0
    if [[ -n "$control_logs" ]]; then
        local events
        events=$(echo "$control_logs" | xargs grep -h \
            "Rate limit\|Resume verified\|resume not confirmed\|WATCHDOG\|Aborting\|Max retries\|resetting retry\|Sent retry resume" \
            2>/dev/null | sort -r | head -8) || true
        if [[ -n "$events" ]]; then
            while IFS= read -r line; do
                echo "    $line"
                event_count=$(( event_count + 1 ))
            done <<< "$events"
        fi
    fi
    if (( event_count == 0 )); then
        echo "    (no significant events in logs)"
    fi
}

# ─── Attach Mode (monitor existing tmux pane) ─────────────────────────────

run_attach_mode() {
    local target="${1:-}"
    local capture_file="$LOG_DIR/attach-$(date '+%Y%m%d-%H%M%S')-output.log"

    # If no target specified, auto-detect or list panes
    if [[ -z "$target" ]]; then
        if ! command -v tmux &>/dev/null || ! tmux list-sessions &>/dev/null 2>&1; then
            echo "ERROR: No tmux sessions found. Start Claude in a tmux pane first." >&2
            return 1
        fi

        # Collect all panes
        local panes
        panes=$(tmux list-panes -a -F '#{session_name}:#{window_index}.#{pane_index} #{pane_current_command} #{pane_id}' 2>/dev/null) || true

        if [[ -z "$panes" ]]; then
            echo "ERROR: No tmux panes found." >&2
            return 1
        fi

        local pane_count
        pane_count=$(echo "$panes" | wc -l)

        if (( pane_count == 1 )); then
            target=$(echo "$panes" | awk '{print $1}')
            echo "Auto-detected single pane: $target"
        else
            echo "Multiple tmux panes found. Pick one:"
            echo ""
            local i=1
            while IFS= read -r line; do
                printf "  [%d] %s\n" "$i" "$line"
                i=$(( i + 1 ))
            done <<< "$panes"
            echo ""
            read -rp "Enter pane number (1-$pane_count) or tmux target: " choice

            if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= pane_count )); then
                target=$(echo "$panes" | sed -n "${choice}p" | awk '{print $1}')
            else
                target="$choice"
            fi
        fi
    fi

    # Verify target exists
    if ! tmux has-session -t "${target%%.*}" 2>/dev/null && ! tmux display-message -t "$target" -p '#{pane_id}' &>/dev/null; then
        echo "ERROR: tmux target '$target' not found." >&2
        echo "Available sessions:"
        tmux list-sessions 2>/dev/null || echo "  (none)"
        return 1
    fi

    local pane_id
    pane_id=$(tmux display-message -t "$target" -p '#{pane_id}' 2>/dev/null) || pane_id="$target"

    log "ATTACH: Monitoring pane $target (pane_id: $pane_id)"
    log "ATTACH: Capture file: $capture_file"

    touch "$capture_file"

    # Set up pipe-pane to capture output
    tmux pipe-pane -O -t "$target" "cat >> '$capture_file'"

    echo "Attached to tmux pane: $target"
    echo "Monitoring for rate limits..."
    echo "Capture file: $capture_file"
    echo "Log file: $SESSION_LOG"
    echo ""
    echo "Press Ctrl+C to stop monitoring (pane keeps running)."
    echo ""

    # Cleanup pipe on exit
    cleanup_pipe() {
        tmux pipe-pane -t "$target" 2>/dev/null || true
        log "ATTACH: Pipe closed for $target"
        echo ""
        echo "Stopped monitoring. Pipe-pane closed."
    }
    trap cleanup_pipe EXIT INT TERM

    # Monitor loop (adapted from monitor_session)
    local retries=0
    local last_size=0

    while true; do
        # Check if the pane still exists
        if ! tmux display-message -t "$target" -p '#{pane_id}' &>/dev/null; then
            log "ATTACH: Pane $target no longer exists"
            notify "Claude Auto (attach)" "Pane $target closed."
            return 0
        fi

        # Check for new output
        if [[ -f "$capture_file" ]]; then
            local current_size
            current_size=$(stat -c%s "$capture_file" 2>/dev/null || echo "0")

            if (( current_size > last_size )); then
                local new_content
                new_content=$(tail -c +"$((last_size + 1))" "$capture_file" 2>/dev/null) || true
                last_size=$current_size

                # Strip ANSI escape codes
                local clean_content
                clean_content=$(echo "$new_content" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' 2>/dev/null) || clean_content="$new_content"

                if matches_rate_limit "$clean_content"; then
                    retries=$(( retries + 1 ))
                    log "ATTACH: Rate limit detected! (retry $retries/$MAX_RETRIES)"
                    log "ATTACH: Matched text: $(echo "$clean_content" | grep -iE "$(IFS='|'; echo "${RATE_LIMIT_PATTERNS[*]}")" | head -3)"

                    if (( retries > MAX_RETRIES )); then
                        log "ATTACH: Max retries ($MAX_RETRIES) exceeded. Stopping monitor."
                        notify "Claude Auto (attach)" "Max retries exceeded ($MAX_RETRIES). Pane: $target"
                        return 1
                    fi

                    local wait_secs
                    wait_secs=$(parse_wait_time "$clean_content")

                    if [[ "$wait_secs" == "-1" ]]; then
                        log "ATTACH: Wait time exceeds maximum cap. Aborting."
                        notify "Claude Auto (attach)" "Wait time too long. Aborting. Pane: $target"
                        return 1
                    fi

                    local human_wait
                    human_wait=$(format_duration "$wait_secs")
                    log "ATTACH: Waiting $human_wait before auto-resume..."
                    notify "Claude Auto (attach)" "Rate limit hit. Resuming in $human_wait (attempt $retries/$MAX_RETRIES)"

                    # Schedule persistent fallback (survives if this process dies)
                    schedule_persistent_resume "$target" "$wait_secs"

                    sleep "$wait_secs"

                    # Check pane still exists after sleep
                    if ! tmux display-message -t "$target" -p '#{pane_id}' &>/dev/null; then
                        log "ATTACH: Pane ended during wait. Done."
                        cancel_persistent_resume "$target"
                        return 0
                    fi

                    # Cancel the persistent fallback — we're alive and handling it
                    cancel_persistent_resume "$target"

                    # Dismiss any active interactive picker (e.g. /rate-limit-options)
                    sleep 2
                    tmux send-keys -t "$target" Escape
                    sleep 1
                    tmux send-keys -t "$target" Escape
                    sleep 2

                    # Verify the prompt is ready
                    local pane_line
                    pane_line=$(tmux capture-pane -t "$target" -p -S -1 2>/dev/null) || true
                    if echo "$pane_line" | grep -q '❯\|>\|⏵'; then
                        log "ATTACH: Prompt detected, sending resume"
                    else
                        log "ATTACH: WARNING — prompt not detected ('$pane_line'), sending resume anyway"
                    fi

                    log "ATTACH: Sending resume command ($CLAUDE_BIN --continue)"
                    tmux send-keys -t "$target" "$CLAUDE_BIN --continue" Enter

                    notify "Claude Auto (attach)" "Auto-resumed! Pane: $target (attempt $retries/$MAX_RETRIES)"

                    # Verify Claude actually resumed by checking for new output
                    sleep 5
                    local verify_start verify_size
                    verify_start=$(date +%s)
                    verify_size=$(stat -c%s "$capture_file" 2>/dev/null || echo "0")
                    local resume_confirmed=false

                    while (( $(date +%s) - verify_start < 30 )); do
                        sleep 5
                        local check_size
                        check_size=$(stat -c%s "$capture_file" 2>/dev/null || echo "0")
                        if (( check_size > verify_size + 50 )); then
                            resume_confirmed=true
                            log "ATTACH: Resume verified — new output detected"
                            break
                        fi
                    done

                    if ! $resume_confirmed; then
                        log "ATTACH: WARNING — resume not confirmed (no new output after 30s)"
                        notify "Claude Auto (attach)" "Resume may have failed. Retrying. Pane: $target"
                        tmux send-keys -t "$target" Escape
                        sleep 1
                        tmux send-keys -t "$target" Escape
                        sleep 2
                        tmux send-keys -t "$target" "$CLAUDE_BIN --continue" Enter
                        log "ATTACH: Sent retry resume after verification failure"
                    fi

                    # Reset size tracking
                    last_size=$(stat -c%s "$capture_file" 2>/dev/null || echo "0")
                fi
            fi
        fi

        # Check context window status (|| true: never kill monitor on context check failure)
        handle_context_check "ATTACH" "$target" || true

        sleep 5
    done
}

# ─── Main ────────────────────────────────────────────────────────────────────

main() {
    mkdir -p "$LOG_DIR"
    load_config

    # Set up session log
    local ts
    ts=$(date '+%Y%m%d-%H%M%S')
    SESSION_LOG="$LOG_DIR/${ts}.log"
    export SESSION_LOG

    rotate_logs
    cleanup_stale_sessions

    # Handle our own flags
    case "${1:-}" in
        --dry-run)
            run_dry_run
            return 0
            ;;
        --test-notify)
            notify "Claude Auto Test" "Notifications are working!"
            echo "Notification sent (check your desktop)."
            return 0
            ;;
        --status)
            show_status
            return 0
            ;;
        --health)
            show_health
            return 0
            ;;
        --attach)
            run_attach_mode "${2:-}"
            return $?
            ;;
        --help|-h)
            cat <<HELP
claude-auto — Auto-resume Claude Code on rate limits + context monitoring

Usage:
  claude-auto [claude args...]         Interactive mode (tmux)
  claude-auto -p "prompt" [args...]    Print mode (transparent retry)
  claude-auto --attach [target]        Monitor an already-running tmux pane
  claude-auto --dry-run                Test rate limit detection & parsing
  claude-auto --test-notify            Test desktop notifications
  claude-auto --status                 Show active sessions, context %, & logs
  claude-auto --health                 Health report: resume success rate, watchdog, events
  claude-auto --help                   This help message

Claude binary: $CLAUDE_BIN
Config: ~/.claude-auto/claude-auto.conf
Logs:   ~/.claude-auto/logs/

Context monitoring:
  Status line writes context % to ~/.claude-auto/context-status.json
  Thresholds: warn=${CONTEXT_WARN_THRESHOLD}%, critical=${CONTEXT_CRITICAL_THRESHOLD}%
  Action on critical: ${CONTEXT_ACTION} (notify or compact)
  PreCompact hook logs to ~/.claude-auto/logs/compaction.log
  SessionStart hook injects task state from ~/.claude-auto/state/current-task.md

Examples:
  claude-auto                          # Start interactive Claude in tmux
  claude-auto --resume                 # Resume last session in tmux
  claude-auto -p "explain main.py"     # Print mode with auto-retry
  claude-auto --attach                 # Auto-detect & monitor a tmux pane
  claude-auto --attach mysession       # Monitor specific tmux session
  claude-auto --attach %3              # Monitor specific pane ID

Bypass alias: command claude [args]    # Run real binary directly
HELP
            return 0
            ;;
    esac

    # Detect print mode vs interactive
    local is_print_mode=false
    for arg in "$@"; do
        if [[ "$arg" == "-p" || "$arg" == "--print" ]]; then
            is_print_mode=true
            break
        fi
    done

    if $is_print_mode; then
        log "MODE: print"
        run_print_mode "$@"
    else
        log "MODE: interactive"
        run_interactive_mode "$@"
    fi
}

main "$@"
