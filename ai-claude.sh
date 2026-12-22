#!/usr/bin/env bash
# AI Claude Safe Launcher & Updater
# Multi-account: if ai-claude-accounts.json exists (git-ignored; see ai-claude-accounts.example.json),
#   start/start-pf pick the first account by rank with 5h and 7d usage < 90% (else the least used;
#   if all are at 100%, the one whose limit resets first).
#   Each non-default account needs its own config_dir; log in once with: CLAUDE_CONFIG_DIR=<dir> claude (/login).
# Default (no args): best-effort update of the Claude Code cask (brew), then
#   ALWAYS launches Claude Code via 'caffeinate -d -m -- claude --remote-control'
#   with proxies unset. If running from home directory, redirects to ~/Documents.
# Commands:
#   ./ai-claude.sh                 -> update (best-effort) + start Claude (default)
#   ./ai-claude.sh start [args]    -> same, explicit; extra args are passed to claude
#   ./ai-claude.sh start-pf [args] -> same, with '--agent pf-agt-orchestrator'; if not inside ~/Documents/reps-personal/pf, warns and asks to move there (aborts if declined)
#   ./ai-claude.sh check-update    -> only reports whether a newer version exists (installs nothing)
#   ./ai-claude.sh update-claude   -> brew upgrade --cask claude-code (only if outdated)

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CASK="claude-code"
ACCOUNTS_FILE="${AI_CLAUDE_ACCOUNTS_FILE:-$SCRIPT_DIR/ai-claude-accounts.json}"
USAGE_THRESHOLD=90

# --- Helpers ---------------------------------------------------------------

# accountUsage CONFIG_DIR: prints "<5h%> <7d%> <5h reset epoch> <7d reset epoch>" for the account logged in under that dir, or fails.
# Uses the undocumented OAuth usage endpoint; the token comes from the macOS keychain
# (service name is suffixed with sha256(dir)[:8] for non-default dirs) or <dir>/.credentials.json.
accountUsage() {
  local dir="$1" svc="Claude Code-credentials" creds token
  if [[ "$dir" != "$HOME/.claude" ]]; then
    svc+="-$(printf '%s' "$dir" | shasum -a 256 | cut -c1-8)"
  fi
  creds="$(security find-generic-password -s "$svc" -w 2>/dev/null || cat "$dir/.credentials.json" 2>/dev/null)" || return 1
  token="$(jq -er '.claudeAiOauth.accessToken' <<<"$creds")" || return 1
  curl -fsS --max-time 10 https://api.anthropic.com/api/oauth/usage \
    -H "Authorization: Bearer $token" -H "anthropic-beta: oauth-2025-04-20" |
    jq -er 'def e: if . == null then 9999999999 else (sub("\\.[0-9]+";"") | sub("\\+00:00$";"Z") | fromdateiso8601) end;
      "\(.five_hour.utilization) \(.seven_day.utilization) \(.five_hour.resets_at | e) \(.seven_day.resets_at | e)"'
}

# selectAccount: reads the accounts file (sorted by rank) and exports CLAUDE_CONFIG_DIR for the chosen one.
# Accounts whose directory does not exist are ignored. Choice:
#   1. first account by rank with 5h and 7d usage both < USAGE_THRESHOLD;
#   2. else, among accounts not saturated (no limit at 100%), the lowest max(5h, 7d);
#   3. else (all saturated), the one whose saturated limits all reset soonest.
# Accounts whose usage cannot be read are skipped (last resort: the top-ranked one). No file -> default login.
selectAccount() {
  [[ -f "$ACCOUNTS_FILE" ]] || return 0
  local name dir u5 u7 r5 r7 usage best="" bestDir="" first="" firstDir="" rows="" pick blocked free
  while IFS=$'\t' read -r name dir; do
    dir="${dir/#\~/$HOME}"
    [[ -d "$dir" ]] || { echo -e "${YELLOW}[$name] directory $dir does not exist, ignoring.${NC}" >&2; continue; }
    [[ -z "$first" ]] && { first="$name"; firstDir="$dir"; }
    if ! usage="$(accountUsage "$dir")"; then
      echo -e "${YELLOW}[$name] could not read usage (not logged in?), skipping.${NC}" >&2
      continue
    fi
    read -r u5 u7 r5 r7 <<<"$usage"
    echo -e "${GREEN}[$name] 5h: ${u5}%  7d: ${u7}%${NC}" >&2
    if awk -v a="$u5" -v b="$u7" -v t="$USAGE_THRESHOLD" 'BEGIN{exit !(a<t && b<t)}'; then
      best="$name"; bestDir="$dir"; break
    fi
    rows+="$name"$'\t'"$dir"$'\t'"$u5"$'\t'"$u7"$'\t'"$r5"$'\t'"$r7"$'\n'
  done < <(jq -r '.accounts | sort_by(.rank)[] | [.name, .config_dir] | @tsv' "$ACCOUNTS_FILE")
  if [[ -z "$best" && -n "$rows" ]]; then
    # rows keep rank order; strict comparisons make ties go to the better rank
    pick="$(awk -F'\t' 'NF < 6 { next } {
      blocked = ($3 >= 100 || $4 >= 100); score = ($3 > $4) ? $3 : $4
      free = 0; if ($3 >= 100) free = $5; if ($4 >= 100 && $6 > free) free = $6
      better = (++n == 1) || (bBlocked && !blocked) || (blocked == bBlocked && (blocked ? free < bFree : score < bScore))
      if (better) { bName=$1; bDir=$2; bBlocked=blocked; bScore=score; bFree=free }
    } END { print bName "\t" bDir "\t" bBlocked "\t" bFree }' <<<"$rows")"
    IFS=$'\t' read -r best bestDir blocked free <<<"$pick"
    if [[ "$blocked" == 1 ]]; then
      echo -e "${YELLOW}All accounts are at their limit; '$best' frees up first ($(date -r "$free" '+%Y-%m-%d %H:%M')).${NC}" >&2
    fi
  fi
  if [[ -z "$best" ]]; then
    best="$first"; bestDir="$firstDir"
    echo -e "${YELLOW}No usage readable for any account; using top-ranked: $best${NC}" >&2
  fi
  echo -e "${GREEN}Using account: $best${NC}" >&2
  [[ "$bestDir" == "$HOME/.claude" ]] && unset CLAUDE_CONFIG_DIR || export CLAUDE_CONFIG_DIR="$bestDir"
}

# startClaude [claude args...]: launches Claude Code interactively
startClaude() {
  if [[ "$PWD" == "$HOME" ]]; then
    cd "$HOME/Documents"
  fi
  selectAccount
  # Proxies are already unset by runUpdateClaude (sourced in this shell); exec inherits the env.
  PONYTAIL_DEFAULT_MODE=lite exec caffeinate -d -m -- claude --remote-control "$@"
}

# startClaudePf: like startClaude, with the pf-agt-orchestrator agent; asks to move to the PF repo if outside it, aborts otherwise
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
  startClaude --agent pf-agt-orchestrator "$@"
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
