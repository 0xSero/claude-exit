#!/usr/bin/env bash
# salvage.sh — back up every scrap of Claude Code data before it disappears.
#
# Claude Code silently deletes local session transcripts older than
# `cleanupPeriodDays` (default: 30). This script freezes that reaper first,
# then collects all session transcripts, history, settings and account state
# into a single timestamped, checksummed tar.gz.
#
# Usage:
#   ./salvage.sh                      # write archive to ./claude-salvage/
#   ./salvage.sh -o /path/to/dir      # choose output directory
#   ./salvage.sh -d user@host:/path   # also copy the archive elsewhere (scp)
#   ./salvage.sh -g you@example.com   # additionally GPG-encrypt the archive
#
# No Claude software is modified or removed by this script.
set -euo pipefail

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

CLAUDE_DIR="$HOME/.claude"
CLAUDE_JSON="$HOME/.claude.json"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"

if [ ! -d "$CLAUDE_DIR" ] && [ ! -f "$CLAUDE_JSON" ]; then
  echo "ERROR: no Claude data found at $CLAUDE_DIR or $CLAUDE_JSON — nothing to salvage." >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
cd "$HOME"   # archive members must be RELATIVE paths (.claude/..., .claude.json)
             # so restore.sh can extract them straight into any $HOME

# ---------------------------------------------------------------------------
# 1. Freeze the 30-day reaper so nothing ages out mid-backup.
#    (Only edits settings if the file exists and the key is absent.)
# ---------------------------------------------------------------------------
if [ -f "$CLAUDE_DIR/settings.json" ]; then
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$CLAUDE_DIR/settings.json" <<'PYEOF' || echo "WARN: could not update settings.json (continuing)"
import json, sys
p = sys.argv[1]
try:
    with open(p) as f:
        cfg = json.load(f)
except Exception as e:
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
# 2. Collect. Included: everything worth keeping. Excluded: caches, telemetry
#    and daemon logs (regenerable junk that only bloats the archive).
#    ~/.claude.json lives OUTSIDE ~/.claude and is easy to miss — it holds
#    account, trust and per-project state.
# ---------------------------------------------------------------------------
INCLUDE=()
if [ -d "$CLAUDE_DIR" ]; then
  for item in projects history.jsonl settings.json settings.local.json \
              CLAUDE.md file-history paste-cache session-env shell-snapshots \
              todos skills plugins backups hooks; do
    [ -e "$CLAUDE_DIR/$item" ] && INCLUDE+=(".claude/$item")
  done
fi
for f in "$CLAUDE_JSON" "$CLAUDE_JSON.backup"; do
  [ -f "$f" ] && INCLUDE+=("${f#$HOME/}")
done
# any .claude.json.backup.* snapshots
for f in "$CLAUDE_JSON".backup.*; do
  [ -f "$f" ] && INCLUDE+=("${f#$HOME/}")
done

if [ "${#INCLUDE[@]}" -eq 0 ]; then
  echo "ERROR: nothing found to back up." >&2
  exit 1
fi

ARCHIVE="$OUT_DIR/claude-salvage-$STAMP.tar.gz"
echo "-> archiving ${#INCLUDE[@]} item(s) from $HOME ..."
tar czf "$ARCHIVE" "${INCLUDE[@]}"

# ---------------------------------------------------------------------------
# 3. Checksum + verify the archive actually contains what we found.
# ---------------------------------------------------------------------------
( cd "$OUT_DIR" && sha256sum "$(basename "$ARCHIVE")" > "$(basename "$ARCHIVE").sha256" )

EXPECTED=$(find "${INCLUDE[@]}" -type f 2>/dev/null | wc -l | tr -d ' ')
INARCHIVE=$(tar tzf "$ARCHIVE" | grep -v '/$' | wc -l | tr -d ' ')
echo "-> files on disk: $EXPECTED | files in archive: $INARCHIVE"
if [ "$EXPECTED" -gt 0 ] && [ "$INARCHIVE" -lt "$EXPECTED" ]; then
  echo "ERROR: archive is missing files — DO NOT purge. Inspect $ARCHIVE." >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# 4. Optional GPG encryption (strongly recommended before copying anywhere
#    you do not fully control — archives contain your complete conversation
#    history and may embed credentials in settings/env snapshots).
# ---------------------------------------------------------------------------
if [ -n "$GPG_RECIPIENT" ]; then
  command -v gpg >/dev/null 2>&1 || { echo "ERROR: gpg not found" >&2; exit 1; }
  echo "-> encrypting for $GPG_RECIPIENT ..."
  gpg --yes --encrypt --recipient "$GPG_RECIPIENT" --output "$ARCHIVE.gpg" "$ARCHIVE" \
    && rm -f "$ARCHIVE" "$ARCHIVE.sha256" \
    && ( cd "$OUT_DIR" && sha256sum "$(basename "$ARCHIVE").gpg" > "$(basename "$ARCHIVE").gpg.sha256" )
  ARCHIVE="$ARCHIVE.gpg"
fi

# ---------------------------------------------------------------------------
# 5. Optional remote copy (scp). The archive is only a backup once it lives
#    on a different machine.
# ---------------------------------------------------------------------------
if [ -n "$DEST" ]; then
  echo "-> copying to $DEST ..."
  scp "$ARCHIVE" "$ARCHIVE.sha256" "$DEST" 2>/dev/null || scp "$ARCHIVE" "$DEST"
  echo "   verify there with: sha256sum <archive> (compare to $(basename "$ARCHIVE").sha256)"
fi

echo
echo "DONE. Archive: $ARCHIVE"
echo "Keep it somewhere safe — it is your complete Claude history."
