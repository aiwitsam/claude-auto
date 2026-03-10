#!/usr/bin/env bash
# claude-auto installer
# Usage: ./install.sh [--alias]
#   --alias    Add shell alias (claude → claude-auto) to ~/.bashrc

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/bin"
CONF_DIR="$HOME/.claude-auto"
CLAUDE_SETTINGS="$HOME/.claude/settings.json"

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

step() { echo -e "${CYAN}→${NC} $1"; }
ok()   { echo -e "  ${GREEN}✓${NC} $1"; }
warn() { echo -e "  ${YELLOW}!${NC} $1"; }

echo ""
echo "  ╔═══════════════════════════════╗"
echo "  ║     claude-auto installer     ║"
echo "  ╚═══════════════════════════════╝"
echo ""

# ── Dependencies ─────────────────────────────────────────────────────────────

step "Checking dependencies..."
for cmd in bash tmux jq; do
    if command -v "$cmd" &>/dev/null; then
        ok "$cmd found"
    else
        warn "$cmd NOT FOUND — install it first (sudo apt install $cmd)"
        if [[ "$cmd" != "tmux" ]]; then
            echo "  ERROR: $cmd is required. Aborting." >&2
            exit 1
        fi
    fi
done

if command -v notify-send &>/dev/null; then
    ok "notify-send found (desktop notifications enabled)"
else
    warn "notify-send not found — notifications disabled (sudo apt install libnotify-bin)"
fi

# ── Main script ──────────────────────────────────────────────────────────────

step "Installing claude-auto to $BIN_DIR..."
mkdir -p "$BIN_DIR"
cp "$SCRIPT_DIR/claude-auto" "$BIN_DIR/claude-auto"
chmod +x "$BIN_DIR/claude-auto"
ok "claude-auto → $BIN_DIR/claude-auto"

# ── Config & hooks ───────────────────────────────────────────────────────────

step "Setting up $CONF_DIR..."
mkdir -p "$CONF_DIR"/{hooks,state,logs}

if [[ ! -f "$CONF_DIR/claude-auto.conf" ]]; then
    cp "$SCRIPT_DIR/claude-auto.conf" "$CONF_DIR/"
    ok "claude-auto.conf installed"
else
    ok "claude-auto.conf already exists (preserved)"
fi

cp "$SCRIPT_DIR/statusline.sh" "$CONF_DIR/"
cp "$SCRIPT_DIR/hooks/pre-compact.sh" "$CONF_DIR/hooks/"
cp "$SCRIPT_DIR/hooks/session-start.sh" "$CONF_DIR/hooks/"
chmod +x "$CONF_DIR/statusline.sh" "$CONF_DIR/hooks/"*.sh
ok "statusline.sh + hooks installed"

# ── Tmux config ─────────────────────────────────────────────────────────────

step "Installing tmux config (mouse scrolling)..."
TMUX_GUARD="# claude-auto tmux config"
if [[ -f "$HOME/.tmux.conf" ]] && grep -qF "$TMUX_GUARD" "$HOME/.tmux.conf" 2>/dev/null; then
    ok "tmux config already installed in ~/.tmux.conf"
elif [[ -f "$HOME/.tmux.conf" ]] && grep -q "set -g mouse on" "$HOME/.tmux.conf" 2>/dev/null; then
    ok "mouse mode already enabled in ~/.tmux.conf (skipped)"
else
    echo "" >> "$HOME/.tmux.conf"
    cat "$SCRIPT_DIR/tmux.conf" >> "$HOME/.tmux.conf"
    ok "Appended mouse mode to ~/.tmux.conf"
    # Reload tmux config if tmux is running
    if command -v tmux &>/dev/null && tmux list-sessions &>/dev/null 2>&1; then
        tmux source-file "$HOME/.tmux.conf" 2>/dev/null && ok "tmux config reloaded" || true
    fi
fi

# ── Claude Code hooks ────────────────────────────────────────────────────────

step "Registering Claude Code hooks..."
if [[ -f "$CLAUDE_SETTINGS" ]]; then
    # Check if hooks already exist
    if jq -e '.hooks.PreCompact' "$CLAUDE_SETTINGS" &>/dev/null; then
        ok "PreCompact hook already registered"
    else
        # Add PreCompact hook
        jq '.hooks.PreCompact = [{"matcher": "*", "hooks": [{"type": "command", "command": "bash '"$HOME"'/.claude-auto/hooks/pre-compact.sh", "timeout": 10}]}]' \
            "$CLAUDE_SETTINGS" > "$CLAUDE_SETTINGS.tmp" && mv "$CLAUDE_SETTINGS.tmp" "$CLAUDE_SETTINGS"
        ok "PreCompact hook registered"
    fi

    if jq -e '.hooks.SessionStart' "$CLAUDE_SETTINGS" &>/dev/null; then
        ok "SessionStart hook already registered"
    else
        # Add SessionStart hook
        jq '.hooks.SessionStart = [{"matcher": "*", "hooks": [{"type": "command", "command": "bash '"$HOME"'/.claude-auto/hooks/session-start.sh", "timeout": 5}]}]' \
            "$CLAUDE_SETTINGS" > "$CLAUDE_SETTINGS.tmp" && mv "$CLAUDE_SETTINGS.tmp" "$CLAUDE_SETTINGS"
        ok "SessionStart hook registered"
    fi
else
    warn "~/.claude/settings.json not found — register hooks manually"
    warn "See README.md for hook configuration"
fi

# ── Shell alias ──────────────────────────────────────────────────────────────

if [[ "${1:-}" == "--alias" ]]; then
    step "Adding shell alias..."
    ALIAS_LINE="alias claude='claude-auto'"
    if grep -qF "$ALIAS_LINE" "$HOME/.bashrc" 2>/dev/null; then
        ok "Alias already in ~/.bashrc"
    else
        echo "" >> "$HOME/.bashrc"
        echo "# claude-auto wrapper" >> "$HOME/.bashrc"
        echo "$ALIAS_LINE" >> "$HOME/.bashrc"
        ok "Added: $ALIAS_LINE to ~/.bashrc"
        warn "Run 'source ~/.bashrc' or open a new terminal to activate"
    fi
fi

# ── PATH check ───────────────────────────────────────────────────────────────

if ! echo "$PATH" | grep -q "$BIN_DIR"; then
    warn "$BIN_DIR is not in your PATH"
    warn "Add this to ~/.bashrc:  export PATH=\"\$HOME/bin:\$PATH\""
fi

# ── Done ─────────────────────────────────────────────────────────────────────

echo ""
echo -e "${GREEN}Installation complete!${NC}"
echo ""
echo "  Next steps:"
echo "    1. Run: claude-auto --dry-run        (test it works)"
echo "    2. Run: claude-auto --status         (check status)"
echo "    3. In Claude Code: /statusline ~/.claude-auto/statusline.sh"
echo ""
echo "  Optional:"
echo "    • Add to CLAUDE.md — see README.md for the context management snippet"
echo "    • Run: ./install.sh --alias          (alias claude → claude-auto)"
echo ""
