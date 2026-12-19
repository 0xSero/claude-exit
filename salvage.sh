#!/usr/bin/env bash
# salvage.sh — back up every scrap of Claude Code and Claude Desktop data.
#
# Claude Code silently deletes local session transcripts older than
# `cleanupPeriodDays` (default: 30). This script freezes that reaper first,
# then collects ~/.claude/ (excluding only regenerable caches, telemetry,
# daemon logs, and debug output), all ~/.claude.json* files,
# ~/.config/anthropic/, and macOS Claude Desktop user data into a single
# timestamped, checksummed tar.gz (chmod 600).
#
# Usage:
#   ./salvage.sh                      # write archive to ./claude-salvage/
#   ./salvage.sh -o /path/to/dir      # choose output directory
#   ./salvage.sh -d user@host:/path   # also copy the archive elsewhere (scp)
#   ./salvage.sh -g you@example.com   # additionally GPG-encrypt the archive
#
# No Claude software is modified or removed by this script.
set -euo pipefail
shopt -s nullglob

OUT_DIR="$PWD/claude-salvage"
DEST=""
GPG_RECIPIENT=""

while getopts "o:d:g:h" opt; do
  case "$opt" in
    o) OUT_DIR="$OPTARG" ;;
    d) DEST="$OPTARG" ;;
    g) GPG_RECIPIENT="$OPTARG" ;;
    h) grep '^#' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "unknown option" >&2; exit 2 ;;
  esac
done

sha256_write() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1"
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1"
  else
    echo "ERROR: neither sha256sum nor shasum found." >&2
    return 1
  fi
}

CLAUDE_DIR="$HOME/.claude"
CLAUDE_JSON="$HOME/.claude.json"
ANTHROPIC_CFG="$HOME/.config/anthropic"
DESKTOP_DIR="$HOME/Library/Application Support/Claude"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"

if [ ! -e "$CLAUDE_DIR" ] && [ ! -e "$CLAUDE_JSON" ] \
   && [ ! -e "$ANTHROPIC_CFG" ] && [ ! -e "$DESKTOP_DIR" ]; then
  EXTRA_JSON=("$HOME"/.claude.json.*)
  if [ "${#EXTRA_JSON[@]}" -eq 0 ]; then
    echo "ERROR: no Claude data found under $HOME — nothing to salvage." >&2
    exit 1
  fi
fi

# Resolve OUT_DIR before changing directory to $HOME so relative -o paths work.
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd -P)"
cd "$HOME"   # archive members must be RELATIVE paths so restore.sh extracts into any $HOME

# ---------------------------------------------------------------------------
# 1. Freeze the 30-day reaper so nothing ages out mid-backup.
# ---------------------------------------------------------------------------
if [ -f "$CLAUDE_DIR/settings.json" ]; then
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$CLAUDE_DIR/settings.json" <<'PYEOF' || echo "WARN: could not update settings.json (continuing)"
import json, sys
p = sys.argv[1]
try:
    with open(p) as f:
        cfg = json.load(f)
except Exception:
    sys.exit(1)
if "cleanupPeriodDays" not in cfg or cfg["cleanupPeriodDays"] < 365:
    old = cfg.get("cleanupPeriodDays")
    cfg["cleanupPeriodDays"] = 9999
    with open(p, "w") as f:
        json.dump(cfg, f, indent=2)
    print(f"-> raised cleanupPeriodDays {old} -> 9999 (transcript reaper disabled)")
PYEOF
  fi
fi

# ---------------------------------------------------------------------------
# 2. Collect using a denylist so custom files, hooks, sessions, jobs, tasks,
#    state, backups, and desktop sessions are never silently dropped.
# ---------------------------------------------------------------------------
EXCLUDES=(
  ".claude/cache"
  ".claude/telemetry"
  ".claude/statsig"
  ".claude/daemon.log"
  ".claude/debug"
  "Library/Application Support/Claude/claude-code"
  "Library/Application Support/Claude/claude-code-vm"
  "Library/Application Support/Claude/Cache.noindex"
  "Library/Application Support/Claude/GPUCache"
  "Library/Application Support/Claude/Code Cache"
  "Library/Application Support/Claude/GraphiteDawnCache"
  "Library/Application Support/Claude/DawnWebGPUCache"
  "Library/Application Support/Claude/DawnGraphiteCache"
  "Library/Application Support/Claude/Shared Dictionary"
  "Library/Application Support/Claude/Partitions"
)

TAR_EXCLUDES=()
FIND_PRUNE=()
for ex in "${EXCLUDES[@]}"; do
  TAR_EXCLUDES+=("--exclude=$ex")
  if [ "${#FIND_PRUNE[@]}" -gt 0 ]; then
    FIND_PRUNE+=("-o")
  fi
  FIND_PRUNE+=("-path" "$ex" "-prune")
done

INCLUDE=()
[ -e ".claude" ] && INCLUDE+=(".claude")
for f in .claude.json .claude.json.*; do
  [ -e "$f" ] && INCLUDE+=("$f")
done
[ -e ".config/anthropic" ] && INCLUDE+=(".config/anthropic")
[ -e "Library/Application Support/Claude" ] && INCLUDE+=("Library/Application Support/Claude")

if [ "${#INCLUDE[@]}" -eq 0 ]; then
  echo "ERROR: nothing found to back up." >&2
  exit 1
fi

ARCHIVE="$OUT_DIR/claude-salvage-$STAMP.tar.gz"
echo "-> archiving ${#INCLUDE[@]} item(s) from $HOME ..."
# Preserve symlinks (no -h) so external targets like operator contracts stay links.
COPYFILE_DISABLE=1 tar czf "$ARCHIVE" "${TAR_EXCLUDES[@]}" "${INCLUDE[@]}"
chmod 600 "$ARCHIVE"

# ---------------------------------------------------------------------------
# 3. Checksum + verify the archive contains every non-excluded file/symlink.
# ---------------------------------------------------------------------------
( cd "$OUT_DIR" && sha256_write "$(basename "$ARCHIVE")" > "$(basename "$ARCHIVE").sha256" )
chmod 600 "$ARCHIVE.sha256"

EXPECTED=$(find "${INCLUDE[@]}" \( "${FIND_PRUNE[@]}" \) -o \( -type f -o -type l \) -print 2>/dev/null | wc -l | tr -d ' ')
INARCHIVE=$(tar tzf "$ARCHIVE" | grep -v '/$' | wc -l | tr -d ' ')
echo "-> files on disk: $EXPECTED | files in archive: $INARCHIVE"
if [ "$EXPECTED" -gt 0 ] && [ "$INARCHIVE" -lt "$EXPECTED" ]; then
  echo "ERROR: archive is missing files — DO NOT purge. Inspect $ARCHIVE." >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# 4. Optional GPG encryption (recommended before copying anywhere you do not
#    fully control — archives contain complete conversation history and may
#    embed credentials in settings/env snapshots).
# ---------------------------------------------------------------------------
if [ -n "$GPG_RECIPIENT" ]; then
  command -v gpg >/dev/null 2>&1 || { echo "ERROR: gpg not found" >&2; exit 1; }
  echo "-> encrypting for $GPG_RECIPIENT ..."
  gpg --yes --encrypt --recipient "$GPG_RECIPIENT" --output "$ARCHIVE.gpg" "$ARCHIVE" \
    && rm -f "$ARCHIVE" "$ARCHIVE.sha256" \
    && ( cd "$OUT_DIR" && sha256_write "$(basename "$ARCHIVE").gpg" > "$(basename "$ARCHIVE").gpg.sha256" )
  chmod 600 "$ARCHIVE.gpg" "$ARCHIVE.gpg.sha256"
  ARCHIVE="$ARCHIVE.gpg"
fi

# ---------------------------------------------------------------------------
# 5. Optional remote copy (scp). The archive is only a backup once it lives
#    on a different machine.
# ---------------------------------------------------------------------------
if [ -n "$DEST" ]; then
  echo "-> copying to $DEST ..."
  scp "$ARCHIVE" "$ARCHIVE.sha256" "$DEST" 2>/dev/null || scp "$ARCHIVE" "$DEST"
  echo "   verify there with: sha256sum <archive> (or shasum -a 256 <archive>)"
fi

echo
echo "DONE. Archive: $ARCHIVE"
echo "Keep it somewhere safe (chmod 600) — it is your complete Claude history."
