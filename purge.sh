#!/usr/bin/env bash
# purge.sh — remove every trace of Claude / Claude Code from this machine.
#
# REFUSES to run unless you point it at a verified salvage archive
# (or explicitly confirm you already have a backup). It never touches
# the backup file itself.
#
# Usage:
#   ./purge.sh --dry-run                     # show what would happen
#   ./purge.sh --backup claude-salvage-....tar.gz --sha256 ....sha256 --yes
#   ./purge.sh --i-have-a-backup --yes      # skip the archive check (risky)
#
# Removes: npm/pacman/brew installs, native installer, Claude Desktop,
#          ~/.claude, ~/.claude.json*, caches. Kills running claude processes.
set -euo pipefail

DRY_RUN=0
CONFIRM=0
BACKUP=""
SHAFILE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run|-n)    DRY_RUN=1 ;;
    --yes|-y)        CONFIRM=1 ;;
    --backup)        BACKUP="$2"; shift ;;
    --sha256)        SHAFILE="$2"; shift ;;
    --i-have-a-backup) BACKUP="TRUST" ;;
    -h|--help)       grep '^#' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done

[ "$(id -u)" -eq 0 ] && { echo "ERROR: run as a normal user, not root." >&2; exit 1; }
[ "$CONFIRM" -eq 1 ] || { echo "ERROR: pass --yes to confirm. Use --dry-run first." >&2; exit 1; }

run() { # wrap every mutation so --dry-run works uniformly
  if [ "$DRY_RUN" -eq 1 ]; then echo "  [dry-run] $*"; else eval "$*"; fi
}

# ---------------------------------------------------------------------------
# 0. Safety gate: prove a backup exists before destroying anything.
# ---------------------------------------------------------------------------
if [ "$BACKUP" != "TRUST" ]; then
  [ -n "$BACKUP" ] || { echo "ERROR: no backup given. Run salvage.sh first, then pass --backup <archive>." >&2; exit 1; }
  [ -f "$BACKUP" ] || { echo "ERROR: backup archive not found: $BACKUP" >&2; exit 1; }
  [ -n "$SHAFILE" ] || SHAFILE="$BACKUP.sha256"
  if [ -f "$SHAFILE" ]; then
    echo "-> verifying backup integrity ..."
    ( cd "$(dirname "$SHAFILE")" && sha256sum -c "$(basename "$SHAFILE")" ) \
      || { echo "ERROR: backup checksum FAILED — aborting purge." >&2; exit 1; }
  else
    echo "WARN: no .sha256 sidecar for the backup; verifying archive lists cleanly instead ..."
    tar tzf "$BACKUP" >/dev/null || { echo "ERROR: backup archive is unreadable — aborting." >&2; exit 1; }
  fi
  # keep an absolute path so later rm can never match it by accident
  BACKUP="$(readlink -f "$BACKUP" 2>/dev/null || echo "$PWD/$BACKUP")"
fi

# ---------------------------------------------------------------------------
# 1. Stop running claude processes (but never touch this script's own tree).
# ---------------------------------------------------------------------------
echo "-> stopping Claude processes ..."
PIDS=$(ps -eo pid,comm,args | grep -iE '(^|/)(claude|claude-code)( |$)|anthropic' \
       | grep -vE 'grep|purge\.sh|salvage\.sh' | awk '{print $1}' || true)
if [ -n "$PIDS" ]; then
  for pid in $PIDS; do
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "  [dry-run] kill $pid ($(ps -p $pid -o args= | head -c 80))"
    else
      kill "$pid" 2>/dev/null || true
    fi
  done
  [ "$DRY_RUN" -eq 0 ] && { sleep 2; for pid in $PIDS; do kill -9 "$pid" 2>/dev/null || true; done; }
else
  echo "  none running."
fi

# ---------------------------------------------------------------------------
# 2. Uninstall every install vector we know about.
# ---------------------------------------------------------------------------
echo "-> uninstalling packages ..."

# npm global package
if command -v npm >/dev/null 2>&1 && npm ls -g --depth=0 2>/dev/null | grep -q 'anthropic-ai/claude-code'; then
  run "npm uninstall -g @anthropic-ai/claude-code"
fi

# Homebrew (formula on Linux/macOS CLI; cask = Claude Desktop on macOS)
if command -v brew >/dev/null 2>&1; then
  brew list --formula 2>/dev/null | grep -q '^claude-code$'  && run "brew uninstall claude-code"
  brew list --cask    2>/dev/null | grep -q '^claude$'      && run "brew uninstall --cask claude"
fi

# Arch Linux / pacman (AUR claude-code)
if command -v pacman >/dev/null 2>&1 && pacman -Q claude-code >/dev/null 2>&1; then
  run "sudo pacman -Rns --noconfirm claude-code"
fi

# Debian/Ubuntu (community packages, best effort)
if command -v apt >/dev/null 2>&1 && dpkg -l 2>/dev/null | grep -q 'claude-code'; then
  run "sudo apt-get remove --purge -y claude-code"
fi

# Native installer (curl -fsSL claude.ai/install.sh)
for p in "$HOME/.local/bin/claude" "$HOME/.claude/local"; do
  [ -e "$p" ] && run "rm -rf '$p'"
done
[ -d "$HOME/.local/share/claude" ] && run "rm -rf '$HOME/.local/share/claude'"

# Claude Desktop (macOS)
[ -d "/Applications/Claude.app" ] && run "rm -rf '/Applications/Claude.app'"
for p in "$HOME/Library/Application Support/Claude" "$HOME/Library/Caches/Claude" \
         "$HOME/Library/Preferences/com.anthropic.claude.plist" \
         "$HOME/Library/Saved Application Support/com.anthropic.claude"; do
  [ -e "$p" ] && run "rm -rf '$p'"
done
# Claude Desktop (Windows, when run from Git Bash / WSL against /mnt/c)
WINDOCS="$(wslpath 'C:/Users' 2>/dev/null || true)"
if [ -n "$WINDOCS" ] && [ -d "$WINDOCS" ]; then
  for u in "$WINDOCS"/*/; do
    for p in "$u/AppData/Local/AnthropicClaude" "$u/AppData/Roaming/Claude"; do
      [ -d "$p" ] && run "rm -rf '$p'"
    done
  done
fi

# ---------------------------------------------------------------------------
# 3. Remove data & config. The backup archive path is explicitly excluded.
# ---------------------------------------------------------------------------
echo "-> removing data and config ..."
TARGETS=("$HOME/.claude" "$HOME/.claude.json" "$HOME/.claude.json.backup")
for f in "$HOME/.claude.json".backup.* "$HOME/.config/anthropic" "$HOME/.cache/claude" "$HOME/.cache/claude-code" "$HOME/.cache/claude-cli-nodejs"; do
  [ -e "$f" ] && TARGETS+=("$f")
done

for t in "${TARGETS[@]}"; do
  [ -e "$t" ] || continue
  if [ -n "$BACKUP" ] && [ "$BACKUP" != "TRUST" ] && [ "$(readlink -f "$t" 2>/dev/null)" = "$BACKUP" ]; then
    echo "  skipping backup file itself: $t"
    continue
  fi
  run "rm -rf '$t'"
done

echo
if [ "$DRY_RUN" -eq 1 ]; then
  echo "DRY RUN complete. Re-run without --dry-run (and with --yes) to execute."
else
  echo "Purge complete. No Claude software or data remains on this machine."
  echo "Your history lives on only in the backup archive — guard it well."
fi
