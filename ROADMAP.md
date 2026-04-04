# Claude-Auto Roadmap

## Current State (v0.3.0 — 2026-04-03)

### What's Built
- Rate limit detection with false-positive filtering (Claude output indicators)
- Auto-resume with Escape dismiss, prompt verification, and resume verification
- Monitor watchdog with respawn loop (3 retries, exponential backoff)
- Retry counter time-decay (resets after 2h gap)
- Per-session systemd timer scoping
- Context exhaustion monitoring with Escape-safe /compact
- Capture file + control log rotation
- `--health` CLI: grade (A-D), event counts, stale session detection, disk usage
- `--status` CLI: active sessions, context %, recent logs
- `--dry-run` CLI: pattern matching verification
- CodeQuest web dashboard at `/ops/claude-auto` with Sprint 2 event columns

### What's Monitored
| Event | Logged | Notified | Dashboard | Health |
|-------|--------|----------|-----------|--------|
| Rate limit detected | Y | Y | Y | Y |
| Resume sent | Y | Y | Y | Y |
| Resume verified | Y | N | Y | Y |
| Resume failed + retry | Y | Y | Y | Y |
| Watchdog respawn | Y | Y | Y | Y |
| Retry counter reset | Y | N | N | Y |
| Abort (gave up) | Y | Y | Y | Y |
| Context warning | Y | Y | N | N |
| Context /compact sent | Y | Y | N | N |
| Stale session | N | N | N | Y |

---

## Deferred: Structured Event Log

**Why:** Every consumer (--health, --status, CodeQuest dashboard) independently greps plain text logs with fragile regex. A single structured event source would make all consumers simpler and more reliable.

**Design:**
- JSON-lines file: `~/.claude-auto/events.jsonl`
- One line per event: `{"ts": 1775016126, "session": "claude-auto-20260331-192542", "event": "rate_limit", "data": {"retry": 1, "wait_secs": 3600}}`
- Event types: `rate_limit`, `resume_sent`, `resume_verified`, `resume_failed`, `watchdog_respawn`, `retry_reset`, `abort`, `context_warn`, `context_compact`, `session_start`, `session_end`
- Helper function: `emit_event() { local json=...; echo "$json" >> "$EVENTS_FILE"; }`
- Rotation: prune events older than 30 days on startup

**Consumers to update:**
- `show_health()` — read events.jsonl instead of grepping logs
- `show_status()` — recent events from jsonl
- CodeQuest `get_session_history()` — read jsonl instead of parsing logs
- CodeQuest dashboard JS — could do live event streaming via SSE

**Effort:** ~2 hours. Low risk but touches every log call site (~20 places).

---

## Deferred: Tailscale-Aware Alerting

**Why:** `notify-send` only works when you're physically at the WSL2 machine. When sessions run on the Ubuntu Desktop via Tailscale mesh, failures are invisible.

**Design options:**
1. **Push notification via ntfy.sh** — self-hosted or public, HTTP POST to send alerts to phone
2. **Slack/Discord webhook** — simple HTTP POST, no auth complexity
3. **Email via Gmail API** — already have OAuth set up for legal-case-aggregator
4. **Mesh relay** — claude-auto on Ubuntu Desktop sends notify-send to WSL2 via `ssh` or mesh-sync

**Recommendation:** ntfy.sh (self-hosted on Ubuntu Desktop). One `curl` call per notification. Phone app for push. No third-party dependency.

**Effort:** ~30 minutes for basic HTTP notifications. ~1 hour for ntfy.sh self-hosted setup.

---

## Deferred: Aggregate Health Metrics

**Why:** `--health` is a point-in-time snapshot. No way to see trends: "are resume failures increasing this week?" or "which projects hit rate limits most?"

**Depends on:** Structured event log (above).

**Design:**
- `claude-auto --report [7d|30d]` — aggregate stats over time window
- Success rate trend (daily), most rate-limited projects, average wait times
- Could feed into CodeQuest dashboard as a chart (retro bar graph)

**Effort:** ~1 hour after structured event log exists.

---

## Deferred: Input Conflict Detection

**Why:** If the user is actively typing when a resume fires, Escape could disrupt their input.

**Design:**
- Before sending Escape, capture the pane's current input line
- If non-empty (user is typing), defer resume by 30s and re-check
- Max 3 deferrals, then send anyway with a warning notification

**Effort:** ~30 minutes. Low priority — only matters if user and auto-resume collide.

---

## Deferred: Session Name Collision Prevention

**Why:** Timestamp has 1-second resolution. Two `claude-auto` invocations in the same second get the same session name.

**Fix:** Change `date '+%Y%m%d-%H%M%S'` to `date '+%Y%m%d-%H%M%S'-$$` (append PID) or use `date +%s%N` for nanosecond precision.

**Effort:** 5 minutes. Trivial.

---

## Priority Order for Future Work

1. **Session name collision fix** — 5 min, trivial, prevents a real (if rare) bug
2. **Structured event log** — foundation for everything else
3. **Tailscale-aware alerting** — visibility when away from machine
4. **Aggregate health metrics** — depends on #2
5. **Input conflict detection** — edge case, lowest priority
