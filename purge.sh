#!/usr/bin/env bash
# purge.sh — remove every trace of Claude / Claude Code from this machine.
#
# REFUSES to execute destructive actions unless you point it at a verified
# salvage archive (or explicitly confirm you already have a backup). It never
# touches the backup file itself or any directory containing it.
#
# Usage:
#   ./purge.sh --dry-run                     # preview what would happen
#   ./purge.sh --backup claude-salvage-....tar.gz --sha256 ....sha256 --yes
#   ./purge.sh --i-have-a-backup --yes      # skip the archive check (risky)
#
# Removes: npm/pacman/brew/apt installs, native installer, Claude Desktop,
#          ~/.claude, ~/.claude.json*, ~/.config/anthropic, caches.
#          Stops running claude / Claude processes by exact binary match.
set -euo pipefail
shopt -s nullglob

DRY_RUN=0
CONFIRM=0
BACKUP=""
SHAFILE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run|-n)    DRY_RUN=1 ;;
    --yes|-y)        CONFIRM=1 ;;
    --backup)        [ $# -ge 2 ] || { echo "ERROR: --backup requires a path" >&2; exit 2; }; BACKUP="$2"; shift ;;
    --sha256)        [ $# -ge 2 ] || { echo "ERROR: --sha256 requires a path" >&2; exit 2; }; SHAFILE="$2"; shift ;;
    --i-have-a-backup) BACKUP="TRUST" ;;
    -h|--help)       grep '^#' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done

sha256_check() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum -c "$1"
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 -c "$1"
  else
    echo "ERROR: neither sha256sum nor shasum found." >&2
    return 1
  fi
}

realpath_compat() {
  local p="$1"
  if command -v readlink >/dev/null 2>&1 && readlink -f "$p" >/dev/null 2>&1; then
    readlink -f "$p"
  elif [ -d "$p" ]; then
    (cd "$p" && pwd -P)
  else
    local dir
    dir="$(dirname -- "$p")"
    (cd "$dir" 2>/dev/null && printf '%s/%s\n' "$(pwd -P)" "$(basename -- "$p")") || printf '%s\n' "$p"
  fi
}

[ "$(id -u)" -eq 0 ] && { echo "ERROR: run as a normal user, not root." >&2; exit 1; }
if [ "$DRY_RUN" -eq 0 ] && [ "$CONFIRM" -eq 0 ]; then
  echo "ERROR: pass --yes to confirm. Use --dry-run first." >&2
  exit 1
fi

run() { # execute directly (no eval) so quotes/special chars in paths are safe
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '  [dry-run]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

# ---------------------------------------------------------------------------
# 0. Safety gate: prove a backup exists before destroying anything.
#    During --dry-run, --backup is optional (if provided, it is still verified).
# ---------------------------------------------------------------------------
if [ "$BACKUP" = "TRUST" ]; then
  :
elif [ -n "$BACKUP" ]; then
  [ -f "$BACKUP" ] || { echo "ERROR: backup archive not found: $BACKUP" >&2; exit 1; }
  [ -n "$SHAFILE" ] || SHAFILE="$BACKUP.sha256"
  if [ -f "$SHAFILE" ]; then
    echo "-> verifying backup integrity ..."
    ( cd "$(dirname -- "$SHAFILE")" && sha256_check "$(basename -- "$SHAFILE")" ) \
      || { echo "ERROR: backup checksum FAILED — aborting purge." >&2; exit 1; }
  else
    echo "WARN: no .sha256 sidecar for the backup; verifying archive lists cleanly instead ..."
    tar tzf "$BACKUP" >/dev/null || { echo "ERROR: backup archive is unreadable — aborting." >&2; exit 1; }
  fi
  BACKUP="$(realpath_compat "$BACKUP")"
elif [ "$DRY_RUN" -eq 1 ]; then
  echo "WARN: --dry-run without --backup (no archive verified). A real purge requires --backup and --yes."
else
  echo "ERROR: no backup given. Run salvage.sh first, then pass --backup <archive>." >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# 1. Stop running Claude processes by exact executable name or known install
#    path (never match arbitrary command lines containing 'anthropic').
# ---------------------------------------------------------------------------
find_claude_pids() {
  local pid comm comm_base args argv0
  ps -eo pid=,comm= 2>/dev/null | while read -r pid comm; do
    [ -n "$pid" ] || continue
    [ "$pid" -eq "$$" ] 2>/dev/null && continue
    [ "$pid" -eq "$PPID" ] 2>/dev/null && continue
    comm_base="$(basename -- "$comm" 2>/dev/null || printf '%s' "$comm")"
    case "$comm_base" in
      claude|claude-code|Claude)
        printf '%s\n' "$pid"
        continue
        ;;
    esac
    case "$comm" in
      */Applications/Claude.app/*|*/.local/share/claude/*)
        printf '%s\n' "$pid"
        ;;
    esac
  done
  ps -eo pid=,args= 2>/dev/null | while read -r pid args; do
    [ -n "$pid" ] || continue
    [ "$pid" -eq "$$" ] 2>/dev/null && continue
    [ "$pid" -eq "$PPID" ] 2>/dev/null && continue
    case "$args" in
      *purge.sh*|*salvage.sh*) continue ;;
    esac
    argv0="${args%% *}"
    case "$argv0" in
      */Applications/Claude.app/*|*/.local/share/claude/*)
        printf '%s\n' "$pid"
        ;;
    esac
  done
}

echo "-> stopping Claude processes ..."
PIDS=()
while read -r pid; do
  [ -n "$pid" ] && PIDS+=("$pid")
done < <(find_claude_pids | sort -u)

if [ "${#PIDS[@]}" -gt 0 ]; then
  for pid in "${PIDS[@]}"; do
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "  [dry-run] kill $pid ($(ps -p "$pid" -o args= 2>/dev/null | head -c 80))"
    else
      kill "$pid" 2>/dev/null || true
    fi
  done
  if [ "$DRY_RUN" -eq 0 ]; then
    sleep 2
    for pid in "${PIDS[@]}"; do
      kill -9 "$pid" 2>/dev/null || true
    done
  fi
else
  echo "  none running."
fi

# ---------------------------------------------------------------------------
# 2. Uninstall every install vector we know about.
# ---------------------------------------------------------------------------
echo "-> uninstalling packages ..."

# npm global package
if command -v npm >/dev/null 2>&1 && npm ls -g --depth=0 2>/dev/null | grep -q 'anthropic-ai/claude-code'; then
  run npm uninstall -g @anthropic-ai/claude-code
fi

# Homebrew (formula on Linux/macOS CLI; cask = Claude Desktop on macOS)
if command -v brew >/dev/null 2>&1; then
  brew list --formula 2>/dev/null | grep -q '^claude-code$' && run brew uninstall claude-code
  brew list --cask    2>/dev/null | grep -q '^claude$'      && run brew uninstall --cask claude
fi

# Arch Linux / pacman (AUR claude-code)
if command -v pacman >/dev/null 2>&1 && pacman -Q claude-code >/dev/null 2>&1; then
  run sudo pacman -Rns --noconfirm claude-code
fi

# Debian/Ubuntu (community packages, best effort)
if command -v apt >/dev/null 2>&1 && dpkg -l 2>/dev/null | grep -q 'claude-code'; then
  run sudo apt-get remove --purge -y claude-code
fi

# Native installer (curl -fsSL claude.ai/install.sh)
for p in "$HOME/.local/bin/claude" "$HOME/.claude/local" "$HOME/.local/share/claude"; do
  [ -e "$p" ] || [ -L "$p" ] && run rm -rf -- "$p"
done

# Claude Desktop (macOS)
[ -d "/Applications/Claude.app" ] && run rm -rf -- "/Applications/Claude.app"
for p in \
  "$HOME/Library/Application Support/Claude" \
  "$HOME/Library/Caches/Claude" \
  "$HOME"/Library/Caches/com.anthropic.claudefordesktop* \
  "$HOME/Library/Preferences/com.anthropic.claude.plist" \
  "$HOME/Library/Preferences/com.anthropic.claudefordesktop.plist" \
  "$HOME/Library/Saved Application Support/com.anthropic.claude" \
  "$HOME"/Library/Saved\ Application\ State/com.anthropic.claude* \
  "$HOME/Library/Logs/Claude" \
  "$HOME"/Library/HTTPStorages/com.anthropic.claudefordesktop* \
  "$HOME"/Library/WebKit/com.anthropic.claudefordesktop*; do
  [ -e "$p" ] || [ -L "$p" ] && run rm -rf -- "$p"
done

# Claude Desktop (Windows, when run from Git Bash / WSL against /mnt/c)
WINDOCS="$(wslpath 'C:/Users' 2>/dev/null || true)"
if [ -n "$WINDOCS" ] && [ -d "$WINDOCS" ]; then
  for u in "$WINDOCS"/*/; do
    for p in "$u/AppData/Local/AnthropicClaude" "$u/AppData/Roaming/Claude"; do
      [ -d "$p" ] && run rm -rf -- "$p"
    done
  done
fi

# ---------------------------------------------------------------------------
# 3. Remove data & config. The backup archive and any ancestor directory
#    containing it are explicitly skipped.
# ---------------------------------------------------------------------------
echo "-> removing data and config ..."
TARGETS=(
  "$HOME/.claude"
  "$HOME/.claude.json"
  "$HOME/.config/anthropic"
  "$HOME/.cache/claude"
  "$HOME/.cache/claude-code"
  "$HOME/.cache/claude-cli-nodejs"
)
for f in "$HOME"/.claude.json.*; do
  [ -e "$f" ] || [ -L "$f" ] && TARGETS+=("$f")
done

for t in "${TARGETS[@]}"; do
  [ -e "$t" ] || [ -L "$t" ] || continue
  if [ -n "$BACKUP" ] && [ "$BACKUP" != "TRUST" ]; then
    target_real="$(realpath_compat "$t")"
    if [ "$target_real" = "$BACKUP" ]; then
      echo "  skipping backup file itself: $t"
      continue
    fi
    case "$BACKUP" in
      "$target_real"/*)
        echo "  skipping directory containing backup archive: $t"
        continue
        ;;
    esac
  fi
  run rm -rf -- "$t"
done

echo
if [ "$DRY_RUN" -eq 1 ]; then
  echo "DRY RUN complete. Re-run with --backup <archive> --yes to execute."
else
  echo "Purge complete. No Claude software or data remains on this machine."
  echo "Your history lives on only in the backup archive — guard it well."
fi
