#!/usr/bin/env bash
# SessionStart hook — on source="compact", reads saved task state and injects
# it into Claude's context via additionalContext
INPUT=$(cat)
SOURCE=$(echo "$INPUT" | jq -r '.source // "startup"')

# Clear context warning flag on any session start
rm -f "$HOME/.claude-auto/.context-warned"

# Security alert check
if [ -f "$HOME/.claude-auto/state/security-alert.md" ]; then
  SECURITY_ALERT=$(cat "$HOME/.claude-auto/state/security-alert.md")
  jq -n --arg ctx "$SECURITY_ALERT" '{
    hookSpecificOutput: {
      hookEventName: "SessionStart",
      additionalContext: ("SECURITY ALERT:\n" + $ctx)
    }
  }'
  exit 0
fi

# Security gate bypass log check
if [ -f "$HOME/.security-gate/bypass-log.txt" ] && [ -s "$HOME/.security-gate/bypass-log.txt" ]; then
  BYPASS_COUNT=$(wc -l < "$HOME/.security-gate/bypass-log.txt")
  jq -n --arg count "$BYPASS_COUNT" '{
    hookSpecificOutput: {
      hookEventName: "SessionStart",
      additionalContext: ("WARNING: Security gate bypass log has " + $count + " entries. Review ~/.security-gate/bypass-log.txt before proceeding.")
    }
  }'
  exit 0
fi

# Only inject task state after compaction or resume
if [ "$SOURCE" = "compact" ] || [ "$SOURCE" = "resume" ]; then
  STATE_FILE="$HOME/.claude-auto/state/current-task.md"
  if [ -f "$STATE_FILE" ]; then
    FILE_AGE=$(( $(date +%s) - $(stat -c%Y "$STATE_FILE") ))
    if [ "$FILE_AGE" -lt 28800 ]; then
      CONTENT=$(cat "$STATE_FILE")
      jq -n --arg ctx "$CONTENT" '{
        hookSpecificOutput: {
          hookEventName: "SessionStart",
          additionalContext: ("RECOVERED TASK STATE (from pre-compaction save):\n" + $ctx + "\n\nReview this and continue where you left off.")
        }
      }'
      exit 0
    fi
  fi
fi
exit 0
