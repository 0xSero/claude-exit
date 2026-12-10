#!/usr/bin/env bash
# restore.sh — put salvaged Claude data back onto a machine.
#
# Usage:
#   ./restore.sh claude-salvage-....tar.gz        # restore into $HOME
#   ./restore.sh claude-salvage-....tar.gz.gpg    # GPG-encrypted archive
set -euo pipefail

[ $# -ge 1 ] || { echo "usage: $0 <salvage-archive.tar.gz[.gpg]>" >&2; exit 2; }
ARCHIVE="$(readlink -f "$1")"
[ -f "$ARCHIVE" ] || { echo "ERROR: not found: $ARCHIVE" >&2; exit 1; }

# verify checksum if a sidecar exists
SHAFILE="$ARCHIVE.sha256"
if [ -f "$SHAFILE" ]; then
  echo "-> verifying checksum ..."
  ( cd "$(dirname "$SHAFILE")" && sha256sum -c "$(basename "$SHAFILE")" ) || { echo "checksum FAILED" >&2; exit 1; }
fi

if [[ "$ARCHIVE" == *.gpg ]]; then
  PLAIN="${ARCHIVE%.gpg}"
  echo "-> decrypting (will prompt) ..."
  gpg --decrypt --output "$PLAIN" "$ARCHIVE"
  ARCHIVE="$PLAIN"
fi

echo "-> extracting into $HOME (existing files are overwritten) ..."
tar xzf "$ARCHIVE" -C "$HOME"

echo "DONE. Restored:"
[ -d "$HOME/.claude" ] && echo "  ~/.claude"
[ -f "$HOME/.claude.json" ] && echo "  ~/.claude.json"
echo "Install Claude Code, sign in, and your sessions will be listed by 'claude --resume'."
