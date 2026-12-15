#!/usr/bin/env bash
# AI Claude Safe Launcher & Updater
# Default (no args): best-effort update of the Claude Code cask (brew), then
#   ALWAYS launches Claude Code via 'caffeinate -d -m -- claude --remote-control'
#   with proxies unset. If running from home directory, redirects to ~/Documents.
# Commands:
#   ./ai-claude.sh                 -> update (best-effort) + start Claude (default)
#   ./ai-claude.sh start [args]    -> same, explicit; extra args are passed to claude
#   ./ai-claude.sh start-pf [args] -> same, with '--agent pf-orchestrator'; if not inside ~/Documents/reps-personal/pf, warns and asks to move there (aborts if declined)
#   ./ai-claude.sh check-update    -> only reports whether a newer version exists (installs nothing)
#   ./ai-claude.sh update-claude   -> brew upgrade --cask claude-code (only if outdated)

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CASK="claude-code"

# --- Helpers ---------------------------------------------------------------

# startClaude [claude args...]: launches Claude Code interactively
startClaude() {
  if [[ "$PWD" == "$HOME" ]]; then
    cd "$HOME/Documents"
  fi
  # Args go through "$@" (not string-interpolated) so quoting is preserved.
  exec caffeinate -d -m -- zsh -c 'source "$1"; shift; PONYTAIL_DEFAULT_MODE=lite claude --remote-control "$@"' \
    _ "$SCRIPT_DIR/unset_proxies.sh" "$@"
}

# startClaudePf: like startClaude, with the pf-orchestrator agent; asks to move to the PF repo if outside it, aborts otherwise
startClaudePf() {
  local pfDir="$HOME/Documents/reps-personal/pf"
  if [[ "$PWD" != "$pfDir" && "$PWD" != "$pfDir"/* ]]; then
    echo -e "${YELLOW}Warning: you are not inside ${pfDir}.${NC}"
    echo -e "${YELLOW}Current directory: ${PWD}${NC}"
    local answer=""
    read -r -p "Move to ${pfDir} and continue? [y/N] " answer || true
    if [[ ! "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then
      echo -e "${RED}Aborted.${NC}"
      exit 1
    fi
    cd "$pfDir"
  fi
  startClaude --agent pf-orchestrator "$@"
}

# isOutdated: succeeds if brew reports a newer claude-code cask.
# brew auto-updates its index (throttled) before 'outdated'.
isOutdated() {
  [ -n "$(brew outdated --cask "$CASK" 2>/dev/null)" ]
}

runCheckUpdate() {
  echo -e "${GREEN}Checking Claude Code updates...${NC}"
  if isOutdated; then
    echo -e "${YELLOW}Update available:${NC} $(brew outdated --cask --verbose "$CASK")"
    echo -e "${YELLOW}Run './ai-claude.sh update-claude' to install it.${NC}"
  else
    echo -e "${GREEN}Claude Code is up to date.${NC}"
  fi
}

runUpdateClaude() {
  # shellcheck source=/dev/null
  source "$SCRIPT_DIR/unset_proxies.sh" 2>/dev/null || true
  if ! isOutdated; then
    echo -e "${GREEN}Claude Code is already up to date. Skipping update.${NC}"
    return 0
  fi
  echo -e "${GREEN}Updating Claude Code...${NC}"
  if brew upgrade --cask "$CASK"; then
    echo -e "${GREEN}Update completed successfully.${NC}"
  else
    echo -e "${RED}The update failed.${NC}"
    return 1
  fi
}

# --- Commands ----------------------------------------------------------------

cmd="${1:-start}"
[ $# -gt 0 ] && shift

case "$cmd" in
  start)
    # Best-effort: an update failure is ignored, Claude must always start.
    runUpdateClaude || true
    startClaude "$@"
    ;;
  start-pf)
    runUpdateClaude || true
    startClaudePf "$@"
    ;;
  check-update)
    runCheckUpdate
    ;;
  update-claude)
    runUpdateClaude
    ;;
  *)
    echo -e "${RED}Unknown command: ${YELLOW}${cmd}${NC}"
    echo -e "${YELLOW}Uso:${NC} ./ai-claude.sh [start|start-pf|check-update|update-claude] [claude args]"
    exit 1
    ;;
esac
