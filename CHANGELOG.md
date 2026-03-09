# Changelog

All notable changes to this project will be documented in this file.

## [0.2.0] - 2026-03-09

### Added
- **Context window monitoring** — three-layer system for detecting and handling context exhaustion
  - Status line script (`statusline.sh`) showing live `CTX: X%` in Claude Code
  - Side-channel file for monitor to read context percentage
  - `PreCompact` hook logging compaction events with per-session counters
  - `SessionStart` hook injecting saved task state after compaction via `additionalContext`
- **Configurable thresholds** — `CONTEXT_WARN_THRESHOLD` (85%) and `CONTEXT_CRITICAL_THRESHOLD` (95%)
- **Configurable action** — `CONTEXT_ACTION` supports `notify` (default) or `compact` (auto-sends `/compact`)
- Context percentage display in `--status` output
- Context monitoring config in `--dry-run` output
- Compaction log at `~/.claude-auto/logs/compaction.log`
- `install.sh` for easy setup
- Public repository with README, LICENSE, CONTRIBUTING, and CHANGELOG

## [0.1.0] - 2026-03-08

### Added
- Initial release
- **Rate limit detection** — regex pattern matching for 9 common rate limit messages
- **Wait time parsing** — extracts hours, minutes, seconds, and absolute times with timezone support
- **Interactive mode** — launches Claude in a tmux session with background monitoring
- **Print mode** — transparent retry for non-interactive `-p` usage
- **Attach mode** — monitor an already-running tmux pane with `--attach`
- Auto-resume with `claude --continue` after wait period
- Configurable retries, wait times, and notification preferences
- Desktop notifications via `notify-send`
- Session logging with automatic rotation
- `--dry-run` for testing pattern matching
- `--status` for viewing active sessions and logs
