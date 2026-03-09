#!/usr/bin/env bash
# Status line script — shows context % AND writes side-channel file for claude-auto
INPUT=$(cat)
USED_PCT=$(echo "$INPUT" | jq -r '.context_window.used_percentage // empty')
SIDECHANNEL="$HOME/.claude-auto/context-status.json"

# Write side-channel for claude-auto monitor
echo "$INPUT" | jq -c '{
  used_pct: (.context_window.used_percentage // 0),
  remaining_pct: (.context_window.remaining_percentage // 100),
  session_id: (.session_id // "unknown"),
  timestamp: now
}' > "$SIDECHANNEL" 2>/dev/null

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
