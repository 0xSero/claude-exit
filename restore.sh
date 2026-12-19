#!/usr/bin/env bash
# restore.sh — put salvaged Claude data back onto a machine.
#
# Usage:
#   ./restore.sh claude-salvage-....tar.gz        # restore into $HOME
#   ./restore.sh claude-salvage-....tar.gz.gpg    # GPG-encrypted archive
set -euo pipefail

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

[ $# -ge 1 ] || { echo "usage: $0 <salvage-archive.tar.gz[.gpg]>" >&2; exit 2; }
ARCHIVE="$(realpath_compat "$1")"
[ -f "$ARCHIVE" ] || { echo "ERROR: not found: $ARCHIVE" >&2; exit 1; }

# verify checksum if a sidecar exists
SHAFILE="$ARCHIVE.sha256"
if [ -f "$SHAFILE" ]; then
  echo "-> verifying checksum ..."
  ( cd "$(dirname -- "$SHAFILE")" && sha256_check "$(basename -- "$SHAFILE")" ) || { echo "checksum FAILED" >&2; exit 1; }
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
[ -d "$HOME/.config/anthropic" ] && echo "  ~/.config/anthropic"
[ -d "$HOME/Library/Application Support/Claude" ] && echo "  ~/Library/Application Support/Claude"
echo "Install Claude Code, sign in, and your sessions will be listed by 'claude --resume'."
