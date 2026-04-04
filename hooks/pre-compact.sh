#!/usr/bin/env bash
# PreCompact hook — logs compaction event, notifies, writes marker
INPUT=$(cat)
TRIGGER=$(echo "$INPUT" | jq -r '.trigger // "unknown"')
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // "unknown"')
CWD=$(echo "$INPUT" | jq -r '.cwd // "unknown"')
TS=$(date '+%Y-%m-%d %H:%M:%S')

mkdir -p "$HOME/.claude-auto/state"

# Track compaction count per session
COUNT_FILE="$HOME/.claude-auto/state/compact-count-${SESSION_ID}"
COUNT=1
[ -f "$COUNT_FILE" ] && COUNT=$(( $(cat "$COUNT_FILE") + 1 ))
echo "$COUNT" > "$COUNT_FILE"

# Write compaction marker (claude-auto reads this)
echo "$TS" > "$HOME/.claude-auto/last-compact-time"

# Log
echo "[$TS] PRE-COMPACT #$COUNT: trigger=$TRIGGER session=${SESSION_ID:0:12} cwd=$CWD" >> "$HOME/.claude-auto/logs/compaction.log"

# Notify
notify-send "Claude Auto" "Context compaction #$COUNT triggered" 2>/dev/null || true
exit 0
