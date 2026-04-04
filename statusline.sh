#!/usr/bin/env bash
# Status line script — shows context % AND writes side-channel files for claude-auto
INPUT=$(cat)
USED_PCT=$(echo "$INPUT" | jq -r '.context_window.used_percentage // empty')
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // "unknown"')
SIDECHANNEL_DIR="$HOME/.claude-auto"

# Per-session file (keyed by session_id for dashboard per-card context)
if [ "$SESSION_ID" != "unknown" ] && [ "$SESSION_ID" != "null" ] && [ -n "$SESSION_ID" ]; then
  echo "$INPUT" | jq -c '{
    used_pct: (.context_window.used_percentage // 0),
    remaining_pct: (.context_window.remaining_percentage // 100),
    session_id: (.session_id // "unknown"),
    project: (.workspace.current_dir // "unknown"),
    timestamp: now
  }' > "$SIDECHANNEL_DIR/context-status-${SESSION_ID}.json" 2>/dev/null
fi

# Global file (backward compat — dashboard global gauge)
echo "$INPUT" | jq -c '{
  used_pct: (.context_window.used_percentage // 0),
  remaining_pct: (.context_window.remaining_percentage // 100),
  session_id: (.session_id // "unknown"),
  project: (.workspace.current_dir // "unknown"),
  timestamp: now
}' > "$SIDECHANNEL_DIR/context-status.json" 2>/dev/null

# Display in status line
if [ -n "$USED_PCT" ]; then
  if [ "$USED_PCT" -gt 90 ] 2>/dev/null; then
    echo "CTX: ${USED_PCT}% [!!!]"
  elif [ "$USED_PCT" -gt 75 ] 2>/dev/null; then
    echo "CTX: ${USED_PCT}% [!]"
  else
    echo "CTX: ${USED_PCT}%"
  fi
fi
