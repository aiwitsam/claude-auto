<p align="center">
  <img src="https://img.shields.io/badge/shell-bash-4EAA25?style=for-the-badge&logo=gnubash&logoColor=white" alt="Bash">
  <img src="https://img.shields.io/badge/claude-code-cc785c?style=for-the-badge&logo=anthropic&logoColor=white" alt="Claude Code">
  <img src="https://img.shields.io/badge/license-MIT-blue?style=for-the-badge" alt="MIT License">
  <img src="https://img.shields.io/badge/platform-linux%20%7C%20wsl2%20%7C%20macos-lightgrey?style=for-the-badge" alt="Platform">
</p>

<h1 align="center">claude-auto</h1>

<p align="center">
  <b>Auto-resume Claude Code sessions on rate limits + context window exhaustion handling</b>
</p>

<p align="center">
  <i>Never lose work to a rate limit or context overflow again.</i>
</p>

---

## What it does

**claude-auto** wraps [Claude Code](https://docs.anthropic.com/en/docs/claude-code) with automatic resilience:

| Problem | Solution |
|---------|----------|
| Rate limit kills your session mid-task | Auto-detects, waits the exact cooldown, and resumes |
| Context window fills up silently | Live `CTX: 78%` status bar + desktop notifications at thresholds |
| Compaction loses your task context | Hooks auto-save and re-inject your task state after compaction |
| You walk away and miss a limit | Desktop notifications + optional auto-`/compact` |

## How it works

```
┌─────────────────────────────────────────────────────────┐
│                    claude-auto                          │
│                                                         │
│  ┌───────────┐  ┌──────────────┐  ┌──────────────────┐ │
│  │ Rate Limit│  │Context Monitor│  │  Task State      │ │
│  │ Detection │  │  (3 layers)  │  │  Recovery        │ │
│  │           │  │              │  │                  │ │
│  │ • Regex   │  │ 1. Statusline│  │ • CLAUDE.md asks │ │
│  │   pattern │  │    (live %)  │  │   Claude to save │ │
│  │   match   │  │ 2. PreCompact│  │   state file     │ │
│  │ • Parse   │  │    hook (93%)│  │ • SessionStart   │ │
│  │   wait    │  │ 3. Monitor   │  │   hook injects   │ │
│  │   time    │  │    (85/95%)  │  │   it back after  │ │
│  │ • Auto    │  │              │  │   compaction     │ │
│  │   resume  │  │              │  │                  │ │
│  └───────────┘  └──────────────┘  └──────────────────┘ │
│                                                         │
│  Modes: interactive (tmux) │ print (-p) │ attach        │
└─────────────────────────────────────────────────────────┘
```

## Installation

```bash
git clone https://github.com/aiwitsam/claude-auto.git
cd claude-auto
./install.sh
```

The installer:
- Copies `claude-auto` to `~/bin/` (creates dir if needed)
- Sets up hooks and config in `~/.claude-auto/`
- Registers Claude Code hooks in `~/.claude/settings.json`
- Optionally adds a shell alias (`claude` → `claude-auto`)

### Manual install

```bash
# Copy the main script
cp claude-auto ~/bin/claude-auto
chmod +x ~/bin/claude-auto

# Set up config directory
mkdir -p ~/.claude-auto/{hooks,state,logs}
cp claude-auto.conf ~/.claude-auto/
cp statusline.sh ~/.claude-auto/
cp hooks/*.sh ~/.claude-auto/hooks/
chmod +x ~/.claude-auto/statusline.sh ~/.claude-auto/hooks/*.sh

# Activate status line in Claude Code
# (run this inside a Claude Code session)
/statusline ~/.claude-auto/statusline.sh
```

## Usage

```bash
# Start Claude in a monitored tmux session
claude-auto

# Start with arguments
claude-auto --resume
claude-auto --model opus

# Print mode (non-interactive, auto-retry on rate limits)
claude-auto -p "explain this codebase"

# Attach to an already-running Claude pane
claude-auto --attach              # auto-detect
claude-auto --attach mysession    # specific session

# Diagnostics
claude-auto --status              # sessions + context % + logs
claude-auto --dry-run             # test rate limit parsing
claude-auto --test-notify         # test desktop notifications
```

### Example: `--status` output

```
=== claude-auto sessions ===
  claude-auto-20260309-141200: 1 windows (attached)

=== Context window ===
  Used: 72%  Remaining: 28%  Session: abc123def456
  (fresh — 3s ago)
  Last compaction: 2026-03-09 13:45:22

=== Recent logs ===
  20260309-141200.log  (24 lines)
  20260309-120000.log  (8 lines)
```

## Context monitoring

### Layer 1: Status line (proactive)

The status line script shows live context usage in Claude Code's status bar:

| Display | Meaning |
|---------|---------|
| `CTX: 42%` | Normal |
| `CTX: 78% [!]` | Above 75% — getting high |
| `CTX: 93% [!!!]` | Above 90% — compaction imminent |

It also writes `~/.claude-auto/context-status.json` as a side-channel for the monitor to read.

### Layer 2: PreCompact hook (reactive)

Fires when Claude Code's auto-compaction triggers (~93% full):
- Logs compaction event with timestamp, trigger, and session ID
- Tracks compaction count per session
- Sends desktop notification
- Writes `last-compact-time` marker

### Layer 3: SessionStart hook (recovery)

After compaction, Claude starts a new session internally. This hook:
- Detects `source: "compact"` in the session start event
- Reads `~/.claude-auto/state/current-task.md` (if < 1 hour old)
- Injects it into Claude via `additionalContext`
- Claude sees its own task notes and picks up where it left off

### Task state file

Add this to your `CLAUDE.md` (the installer does this for you):

```markdown
## Context Window Management

Maintain a running task state file at `~/.claude-auto/state/current-task.md`.
Update it every 3-5 tool uses during multi-step tasks with:
- What you're working on (1-2 sentences)
- Completed steps
- Remaining steps
- Critical context (file paths, decisions, errors)

After compaction: read `~/.claude-auto/state/current-task.md` to recover context.
```

## Configuration

Edit `~/.claude-auto/claude-auto.conf`:

```ini
# Rate limit handling
MAX_RETRIES=3              # Max auto-resume attempts per session
DEFAULT_WAIT=7200          # Fallback wait if parsing fails (2 hours)
WAIT_BUFFER=60             # Extra seconds after parsed wait time
MAX_WAIT=43200             # Cap: 12 hours (aborts if longer)
MIN_WAIT=300               # Floor: 5 minutes
NOTIFICATIONS=true         # Desktop notifications (needs notify-send)
LOG_RETENTION=10           # Number of log files to keep

# Context exhaustion
CONTEXT_WARN_THRESHOLD=85       # Notify at this %
CONTEXT_CRITICAL_THRESHOLD=95   # Take action at this %
CONTEXT_ACTION=notify           # "notify" or "compact"
```

| `CONTEXT_ACTION` | Behavior |
|-------------------|----------|
| `notify` | Desktop notification only — you decide when to compact |
| `compact` | Sends `/compact` to the tmux pane automatically |

## Rate limit detection

claude-auto detects rate limits via regex patterns in Claude's output:

- `rate limit`, `usage limit`, `utilization`
- `try again in X hours/minutes`
- `resets at 9pm (America/Phoenix)`
- `capacity`, `overloaded`, `hit your limit`

It parses the wait time from the message (supporting hours, minutes, seconds, and absolute times with timezones), applies a buffer, and auto-resumes with `claude --continue`.

## File layout

```
~/.claude-auto/
├── claude-auto.conf          # Configuration
├── statusline.sh             # Status line script
├── context-status.json       # Side-channel (written by statusline)
├── last-compact-time         # Last compaction timestamp
├── .context-warned           # Flag to prevent notification spam
├── hooks/
│   ├── pre-compact.sh        # PreCompact hook
│   └── session-start.sh      # SessionStart hook
├── state/
│   ├── current-task.md       # Task state (written by Claude)
│   └── compact-count-*       # Per-session compaction counters
└── logs/
    ├── compaction.log         # Compaction event log
    └── *.log                  # Session logs

~/bin/
└── claude-auto               # Main script (836 lines)

# In the repo:
claude-auto/
└── tmux.conf                 # Tmux config (mouse scrolling) — installed to ~/.tmux.conf
```

## Requirements

- **Claude Code** v2.1.71+ (for PreCompact/SessionStart hooks and status line)
- **bash** 4.0+
- **tmux** (for interactive mode)
- **jq** (for JSON parsing)
- **notify-send** (optional, for desktop notifications)

## Tmux scrolling

claude-auto runs Claude Code inside tmux sessions. By default, tmux doesn't support mouse scrollback, which means you can't scroll through conversation history. The installer appends `set -g mouse on` to your `~/.tmux.conf` to fix this.

If you prefer keyboard-only scrolling, use tmux copy mode: `Ctrl+B`, then `[` to enter scroll mode, and `q` to exit.

## Troubleshooting

**Status line not showing:** Run `/statusline ~/.claude-auto/statusline.sh` inside a Claude Code session.

**No notifications:** Install `notify-send` (`sudo apt install libnotify-bin`) or set `NOTIFICATIONS=false`.

**Hooks not firing:** Verify with `jq '.hooks | keys' ~/.claude/settings.json` — should include `PreCompact` and `SessionStart`.

**Context percentage stuck/stale:** The side-channel file must be < 30 seconds old. If status line isn't running, the monitor skips context checks gracefully.

**Rate limit not detected:** Run `claude-auto --dry-run` to test pattern matching against sample messages.

## License

[MIT](LICENSE)

---

<p align="center">
  Built for long Claude Code sessions that refuse to quit.
</p>
