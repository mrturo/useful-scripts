#!/usr/bin/env bash
# AI Code Puppy Safe Launcher & Updater
# Default (no args): first triggers the non-forced update (update-code-puppy),
#   which is skipped/aborted silently if it hasn't been 7 days yet or if it
#   fails for any other reason, then ALWAYS launches Code Puppy afterwards
#   via 'caffeinate -d -m -- $HOME/.code-puppy-venv/bin/code-puppy -i'.
#   If running from home directory, redirects to ~/Documents first.
#   The installed version is compared against the latest published
#   release FIRST, before any cooldown logic: behind -> update right
#   now (bypassing the cooldown, so Code Puppy's own internal startup
#   auto-updater never gets a chance to fire and stall); already
#   current -> skip immediately, no reinstall of the same version.
#   The day-based cooldown is only a fallback for when that comparison
#   is inconclusive (offline, broken venv, version API unreachable).
# Commands:
#   ./ai-code-puppy.sh                    -> update (best-effort) + start Code Puppy (default)
#   ./ai-code-puppy.sh start              -> update (best-effort) + start Code Puppy (explicit)
#   ./ai-code-puppy.sh start-pf           -> same, but from ~/Documents/reps-personal/pf with '--agent pf-agt-orchestrator'
#   ./ai-code-puppy.sh update-code-puppy       -> update only, stops if <7 days since last update
#   ./ai-code-puppy.sh force-update-code-puppy -> update only, ignoring the 7-day check

set -euo pipefail

# Output colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAST_UPDATE_FILE="$SCRIPT_DIR/.ai-code-puppy-last-update"
UPDATE_INTERVAL_DAYS=4
UPDATE_INTERVAL_SECONDS=$((UPDATE_INTERVAL_DAYS * 24 * 60 * 60))
ALLOWED_DIRECTORIES_FILE="$SCRIPT_DIR/allowed_code_puppy_directories.json"

# --- Helpers ---------------------------------------------------------------

# checkAllowedWorkingDirectory: allows the current directory and all of its
# descendants when they are rooted in one of the configured directories.
# With an empty configuration, the legacy home-directory redirect remains active.
checkAllowedWorkingDirectory() {
  if [ ! -f "$ALLOWED_DIRECTORIES_FILE" ]; then
    echo -e "${RED}Allowed directories configuration was not found:${NC} $ALLOWED_DIRECTORIES_FILE"
    return 1
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo -e "${RED}Python 3 is required to validate the allowed directories.${NC}"
    return 1
  fi

  if ! python3 - "$PWD" "$ALLOWED_DIRECTORIES_FILE" <<'PY'
import json
import os
import sys

current_directory = os.path.realpath(sys.argv[1])
configuration_file = sys.argv[2]
home_directory = os.path.realpath(os.path.expanduser("~"))
documents_directory = os.path.realpath(os.path.join(home_directory, "Documents"))

try:
    with open(configuration_file, encoding="utf-8") as file_handle:
        allowed_directories = json.load(file_handle)
except (OSError, json.JSONDecodeError):
    sys.exit(1)

if not isinstance(allowed_directories, list) or not all(
    isinstance(directory, str) and directory for directory in allowed_directories
):
    sys.exit(1)

# An empty list preserves the legacy behavior: startCodePuppy redirects
# directly from the home directory to ~/Documents.
if not allowed_directories:
    sys.exit(0)

# HOME and ~/Documents are never broad allowed roots. If either path is
# listed, only explicitly listed descendants can be used.
ignored_roots = {home_directory, documents_directory}
for directory in allowed_directories:
    allowed_root = os.path.realpath(os.path.expanduser(directory))
    if allowed_root in ignored_roots:
        if current_directory == allowed_root:
            sys.exit(1)
        continue
    try:
        if os.path.commonpath((current_directory, allowed_root)) == allowed_root:
            sys.exit(0)
    except ValueError:
        continue

sys.exit(1)
PY
  then
    echo -e "${RED}Code Puppy can only be started from an allowed directory or one of its subdirectories.${NC}"
    echo -e "${YELLOW}Current directory:${NC} $PWD"
    echo -e "${YELLOW}Allowed directories are configured in:${NC} $ALLOWED_DIRECTORIES_FILE"
    return 1
  fi

  echo -e "${GREEN}Working directory is allowed: ${PWD}${NC}"
}

# startCodePuppy: launches Code Puppy interactively
startCodePuppy() {
  # If in home directory, redirect to ~/Documents
  if [[ "$PWD" == "$HOME" ]]; then
    cd "$HOME/Documents"
  fi
  exec caffeinate -d -m -- "$HOME/.code-puppy-venv/bin/code-puppy" -i "$@"
}

# startCodePuppyPf: like startCodePuppy, but from the PF repo with the pf-agt-orchestrator agent
startCodePuppyPf() {
  local pfDir="$HOME/Documents/reps-personal/pf"
  if [[ "$PWD" != "$pfDir" && "$PWD" != "$pfDir"/* ]]; then
    cd "$pfDir"
  fi
  startCodePuppy --agent pf-agt-orchestrator --yolo true
}

# secondsSinceLastUpdate: echoes elapsed seconds since last successful update,
# or returns 1 if there is no record yet
secondsSinceLastUpdate() {
  if [ ! -f "$LAST_UPDATE_FILE" ]; then
    return 1
  fi
  local lastLine lastEpoch nowEpoch
  lastLine="$(head -n1 "$LAST_UPDATE_FILE" 2>/dev/null || true)"
  lastEpoch="${lastLine%%|*}"
  if [ -z "$lastEpoch" ] || ! [[ "$lastEpoch" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  nowEpoch="$(date +%s)"
  echo $((nowEpoch - lastEpoch))
  return 0
}

# recordSuccessfulUpdate: persists current date/time as the last successful update
recordSuccessfulUpdate() {
  local nowTs
  nowTs="$(date +"%s|%Y-%m-%d %H:%M:%S")"
  echo "$nowTs" > "$LAST_UPDATE_FILE"
  echo -e "${GREEN}Last successful update date saved: ${YELLOW}${nowTs##*|}${NC}"
}

CODE_PUPPY_VENV_PYTHON="$HOME/.code-puppy-venv/bin/python"
CISCO_VPN_ENDPOINT="https://puppy.walmart.com/api/releases/latest"

# checkCiscoVpn: verifies that Cisco Secure Client reports an active VPN
# connection and that the Puppy API is reachable through the current network.
checkCiscoVpn() {
  local vpnCli=""
  local vpnStatus=""
  local cliCandidate

  for cliCandidate in \
    "/opt/cisco/secureclient/bin/vpn" \
    "/Applications/Cisco/Cisco Secure Client.app/Contents/Resources/vpn"; do
    if [ -x "$cliCandidate" ]; then
      vpnCli="$cliCandidate"
      break
    fi
  done

  if [ -n "$vpnCli" ]; then
    vpnStatus="$("$vpnCli" status 2>/dev/null || true)"
    if ! printf '%s\n' "$vpnStatus" | grep -Eiq 'connected|conectado'; then
      echo -e "${RED}Cisco Secure VPN does not report an active connection.${NC}"
      echo -e "${YELLOW}Connect to the VPN and run this command again.${NC}"
      return 1
    fi
  elif command -v scutil >/dev/null 2>&1; then
    # Fallback for installations where the Cisco CLI is not exposed at the
    # usual path. scutil reports the system VPN connection state.
    vpnStatus="$(scutil --nc list 2>/dev/null || true)"
    if ! printf '%s\n' "$vpnStatus" | grep -Eiq 'Cisco.*Connected|Connected.*Cisco'; then
      echo -e "${RED}No active Cisco Secure VPN connection was found.${NC}"
      echo -e "${YELLOW}Connect to the VPN and run this command again.${NC}"
      return 1
    fi
  else
    echo -e "${RED}Cisco Secure Client was not found on this computer.${NC}"
    return 1
  fi

  if ! curl -skfS --max-time 10 "$CISCO_VPN_ENDPOINT" >/dev/null 2>&1; then
    echo -e "${RED}Cisco Secure VPN appears connected, but the Puppy endpoint is not reachable.${NC}"
    echo -e "${YELLOW}Check the VPN connection and try again.${NC}"
    return 1
  fi

  echo -e "${GREEN}Cisco Secure VPN is active and the Puppy endpoint is responding.${NC}"
}

# getInstalledVersion: echoes the installed code_puppy package version, or
# nothing if it can't be determined (missing venv, broken install, etc).
getInstalledVersion() {
  if [ ! -x "$CODE_PUPPY_VENV_PYTHON" ]; then
    return 1
  fi
  "$CODE_PUPPY_VENV_PYTHON" -c "from code_puppy import __version__; print(__version__)" 2>/dev/null
}

# getLatestAvailableVersion: echoes the latest published version from the
# SAME release-metadata endpoint Code Puppy's own internal auto-updater
# checks (api/releases/latest), or nothing if unreachable/unparsable.
getLatestAvailableVersion() {
  local json
  json="$(curl -skS --max-time 10 "https://puppy.walmart.com/api/releases/latest" 2>/dev/null || true)"
  if [ -z "$json" ]; then
    return 1
  fi
  if [ ! -x "$CODE_PUPPY_VENV_PYTHON" ]; then
    return 1
  fi
  "$CODE_PUPPY_VENV_PYTHON" -c "
import json, sys
try:
    data = json.loads(sys.stdin.read())
    print(data.get('data', {}).get('version', ''))
except Exception:
    pass
" <<<"$json"
}

# versionIsNewer LATEST CURRENT: succeeds (exit 0) only if LATEST is
# strictly newer than CURRENT, using the same dotted-numeric comparison
# Code Puppy's own version_checker.version_is_newer uses, so we never
# disagree with its internal logic (no accidental downgrades either).
versionIsNewer() {
  local latest="$1" current="$2"
  if [ -z "$latest" ] || [ -z "$current" ] || [ ! -x "$CODE_PUPPY_VENV_PYTHON" ]; then
    return 1
  fi
  "$CODE_PUPPY_VENV_PYTHON" -c "
import sys

def as_tuple(v):
    v = (v or '').lstrip('v')
    try:
        return tuple(int(x) for x in v.split('.'))
    except (ValueError, AttributeError):
        return None

latest = as_tuple(sys.argv[1])
current = as_tuple(sys.argv[2])
sys.exit(0 if (latest is not None and current is not None and latest > current) else 1)
" "$latest" "$current"
}

# runUpdatePuppy FORCE: performs the actual update steps.
# FORCE="true" skips the 7-day validation, but the success timestamp is always recorded.
runUpdatePuppy() {
  local force="$1"

  if [ "$force" != "true" ]; then
    # Version check is the SOURCE OF TRUTH now, not the day-based
    # cooldown below. If we can get a definitive answer:
    #   - behind latest  -> update NOW, bypassing the cooldown entirely
    #     (stops Code Puppy's own startup auto-updater from stalling on
    #     a slow dependency install -- see commit history).
    #   - already current -> skip, full stop. No point re-running the
    #     whole install script every N days just to reinstall the same
    #     version.
    # The day-based cooldown only kicks in below as a fallback for when
    # this comparison is inconclusive (offline, broken venv, API down).
    local installedVersion latestVersion
    installedVersion="$(getInstalledVersion || true)"
    latestVersion="$(getLatestAvailableVersion || true)"

    if [ -n "$installedVersion" ] && [ -n "$latestVersion" ]; then
      if versionIsNewer "$latestVersion" "$installedVersion"; then
        echo -e "${YELLOW}Installed version (${installedVersion}) is behind the latest (${latestVersion}).${NC}"
        echo -e "${YELLOW}Updating now, bypassing the ${UPDATE_INTERVAL_DAYS}-day cooldown, to avoid Code Puppy's own startup auto-updater stalling.${NC}"
        force="true"
      else
        echo -e "${GREEN}Already up to date (installed: ${installedVersion}, latest: ${latestVersion}). Skipping update.${NC}"
        return 0
      fi
    fi
  fi

  if [ "$force" != "true" ]; then
    local elapsed
    if elapsed=$(secondsSinceLastUpdate); then
      if [ "$elapsed" -lt "$UPDATE_INTERVAL_SECONDS" ]; then
        local remainingSeconds remainingDays
        remainingSeconds=$((UPDATE_INTERVAL_SECONDS - elapsed))
        remainingDays=$(( (remainingSeconds + 86399) / 86400 ))
        echo -e "${YELLOW}Already updated less than ${UPDATE_INTERVAL_DAYS} days ago.${NC}"
        echo -e "${YELLOW}Approx. ${remainingDays} day(s) remaining until the next update is allowed.${NC}"
        echo -e "${YELLOW}Use './ai-code-puppy.sh force-update-code-puppy' to force it anyway.${NC}"
        return 0
      fi
    fi
  fi

  echo -e "${GREEN}Disabling proxies (unset-proxies)...${NC}"
  # shellcheck source=/dev/null
  source "$SCRIPT_DIR/unset_proxies.sh" 2>/dev/null || true

  echo -e "${GREEN}Updating Code Puppy...${NC}"
  if curl -skSL https://puppy.walmart.com/api/releases/setup_v2 | bash; then
    echo -e "${GREEN}Update completed successfully.${NC}"
    recordSuccessfulUpdate
  else
    echo -e "${RED}The update failed. Last update date was not saved.${NC}"
    return 1
  fi
}

# --- Commands ----------------------------------------------------------------

if ! checkAllowedWorkingDirectory; then
  exit 1
fi

if ! checkCiscoVpn; then
  exit 1
fi

case "${1:-start}" in
  start)
    echo -e "${GREEN}Checking Code Puppy update before starting...${NC}"
    # Best-effort: any block (7 days) or update failure is ignored,
    # the agent must always start.
    runUpdatePuppy "false" || true
    startCodePuppy
    ;;
  start-pf)
    echo -e "${GREEN}Checking Code Puppy update before starting (pf-agt-orchestrator)...${NC}"
    runUpdatePuppy "false" || true
    startCodePuppyPf
    ;;
  update-code-puppy)
    runUpdatePuppy "false"
    ;;
  force-update-code-puppy)
    runUpdatePuppy "true"
    ;;
  *)
    echo -e "${RED}Unknown command: ${YELLOW}${1}${NC}"
    echo -e "${YELLOW}Usage:${NC} ./ai-code-puppy.sh [start|start-pf|update-code-puppy|force-update-code-puppy]"
    exit 1
    ;;
esac
