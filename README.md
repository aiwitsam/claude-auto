# claude-auto — Context Window Exhaustion Handling

> **ARCHIVED (2026-04-04):** This project has been sunset. Session monitoring functionality was absorbed into [CodeQuest](https://github.com/aiwitsam/codequest). This repo is preserved for reference only.

Extension to `~/bin/claude-auto` that detects and handles context window exhaustion in Claude Code sessions.

## Architecture

```
Layer 1: Status Line (PROACTIVE)          Layer 2: PreCompact Hook (REACTIVE)
writes context % to side-channel ──>      fires at ~93%, logs, notifies
claude-auto reads every 5s                writes compaction marker
if >85%: notify
if >95%: action (compact/notify)          Layer 3: SessionStart Hook (RECOVERY)
                                          detects source="compact", reads
                                          task state file, injects into Claude
                                          via additionalContext
```

## Setup

### 1. Activate status line

In Claude Code, run:

```
/statusline ~/.claude-auto/statusline.sh
```

This displays `CTX: X%` in the status bar and writes `~/.claude-auto/context-status.json` for the monitor to read.

### 2. Hooks (auto-registered)

Already added to `~/.claude/settings.json`:

- **PreCompact** → `~/.claude-auto/hooks/pre-compact.sh` (timeout: 10s)
- **SessionStart** → `~/.claude-auto/hooks/session-start.sh` (timeout: 5s)

### 3. Monitor (built into claude-auto)

Both `claude-auto` (interactive) and `claude-auto --attach` now check `context-status.json` every 5 seconds alongside rate-limit monitoring.

## Configuration

In `~/.claude-auto/claude-auto.conf`:

```ini
# Context exhaustion settings
CONTEXT_WARN_THRESHOLD=85       # First desktop notification
CONTEXT_CRITICAL_THRESHOLD=95   # Take action
CONTEXT_ACTION=notify           # "notify" or "compact"
```

| Setting | Default | Description |
|---------|---------|-------------|
| `CONTEXT_WARN_THRESHOLD` | 85 | Percentage that triggers a one-time warning notification |
| `CONTEXT_CRITICAL_THRESHOLD` | 95 | Percentage that triggers the configured action |
| `CONTEXT_ACTION` | notify | `notify` = desktop notification only; `compact` = sends `/compact` to the tmux pane |

## Files

| File | Purpose |
|------|---------|
| `statusline.sh` | Status line script — shows CTX% + writes side-channel |
| `hooks/pre-compact.sh` | PreCompact hook — logs compaction, notifies, writes marker |
| `hooks/session-start.sh` | SessionStart hook — injects task state after compaction |
| `context-status.json` | Side-channel (written by statusline, read by monitor) |
| `last-compact-time` | Timestamp of last compaction (written by pre-compact hook) |
| `state/current-task.md` | Task state file (written by Claude per CLAUDE.md instructions) |
| `state/compact-count-*` | Per-session compaction counters |
| `logs/compaction.log` | Compaction event log |
| `.context-warned` | Flag file to prevent notification spam |

## How task state recovery works

1. `CLAUDE.md` instructs Claude to maintain `~/.claude-auto/state/current-task.md` during multi-step tasks
2. When context hits ~93%, PreCompact hook fires and logs the event
3. After compaction, SessionStart hook fires with `source: "compact"`
4. Hook reads `current-task.md` (if < 1 hour old) and injects it via `additionalContext`
5. Claude sees the recovered task state and continues where it left off

## Verify installation

```bash
# Check hooks are registered
jq '.hooks | keys' ~/.claude/settings.json
# Expected: ["Notification","PostToolUse","PreCompact","PreToolUse","SessionStart"]

# Check scripts are executable
ls -l ~/.claude-auto/statusline.sh ~/.claude-auto/hooks/*.sh

# Test status display
claude-auto --status

# Test dry-run shows context config
claude-auto --dry-run

# Test session-start hook (compact source)
echo '{"source": "compact"}' | bash ~/.claude-auto/hooks/session-start.sh
# Should output nothing if no current-task.md exists

# Test session-start hook (normal startup)
echo '{"source": "startup"}' | bash ~/.claude-auto/hooks/session-start.sh
# Should output nothing
```

## Status line indicators

| Display | Meaning |
|---------|---------|
| `CTX: 42%` | Normal usage |
| `CTX: 78% [!]` | Above 75% — getting high |
| `CTX: 93% [!!!]` | Above 90% — compaction imminent |
