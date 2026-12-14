#!/usr/bin/env bash
# AI Claude PF Launcher
# Runs 'claude --agent pf-orchestrator' via caffeinate with proxies unset.
# If not inside ~/Documents/reps-personal/pf, redirects there first.
# Usage: ./ai-claude-pf.sh

set -euo pipefail

PF_DIR="$HOME/Documents/reps-personal/pf"

if [[ "$PWD" != "$PF_DIR" && "$PWD" != "$PF_DIR"/* ]]; then
  cd "$PF_DIR"
fi

exec caffeinate -d -m -- zsh -c "source $HOME/Documents/scripts/unset_proxies.sh; PONYTAIL_DEFAULT_MODE=lite claude --remote-control --agent pf-orchestrator"
