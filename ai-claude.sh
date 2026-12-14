#!/usr/bin/env bash
# AI Claude Safe Launcher
# Runs 'caffeinate -d -m -- claude' from the current directory (proxies unset).
# If running from home directory, redirects to ~/Documents first.
# Usage: ./ai-claude.sh

set -euo pipefail

# If in home directory, redirect to ~/Documents
if [[ "$PWD" == "$HOME" ]]; then
  cd "$HOME/Documents"
fi

exec caffeinate -d -m -- zsh -c "source $HOME/Documents/scripts/unset_proxies.sh; PONYTAIL_DEFAULT_MODE=lite claude --remote-control"
