# Contributing to claude-auto

Thanks for your interest in contributing!

## Getting started

1. Fork the repo
2. Clone your fork: `git clone https://github.com/YOUR_USERNAME/claude-auto.git`
3. Create a branch: `git checkout -b my-feature`
4. Make your changes
5. Test with `./claude-auto --dry-run` and `bash -n claude-auto`
6. Commit and push
7. Open a pull request

## Development

All scripts are plain bash — no build step needed.

### Testing changes

```bash
# Syntax check all scripts
bash -n claude-auto
bash -n statusline.sh
bash -n hooks/pre-compact.sh
bash -n hooks/session-start.sh

# Test rate limit detection
./claude-auto --dry-run

# Test notifications
./claude-auto --test-notify

# Test session-start hook
echo '{"source": "compact"}' | bash hooks/session-start.sh
echo '{"source": "startup"}' | bash hooks/session-start.sh
```

### Code style

- Use `[[ ]]` for conditionals
- Use `$(command)` over backticks
- Quote variables: `"$var"` not `$var`
- Use `local` for function variables
- Add comments for non-obvious logic
- Keep functions focused and under ~50 lines

## What to contribute

- Additional rate limit patterns for new Claude error messages
- Better wait time parsing for edge cases
- macOS compatibility improvements (launchd notifications, GNU vs BSD tools)
- New `CONTEXT_ACTION` modes
- Tests (even basic smoke tests would be great)
- Documentation improvements

## Reporting issues

Include:
- Your OS and bash version (`bash --version`)
- Claude Code version (`claude --version`)
- Relevant log output from `~/.claude-auto/logs/`
- Steps to reproduce
