# claude-exit

Salvage every Claude Code session and config from a machine, verify the
backup, then remove every trace of Claude software — safely, in that order.

## Why this exists

Claude Code **silently deletes your local session transcripts after 30 days**
(`cleanupPeriodDays` defaults to 30 in `~/.claude/settings.json`). Most people
find this out after the history they wanted is already gone. If you're leaving
Claude, or just want your data out of its silo, you need to grab everything
*before* uninstalling — `~/.claude.json` in particular lives outside the
`~/.claude` directory and is easy to miss.

Three scripts, run in order:

```
./salvage.sh                        # 1. freeze the 30-day reaper, archive everything
./purge.sh --dry-run                # 2. preview the removal (no --yes or --backup needed)
./purge.sh --backup <archive> --sha256 <archive>.sha256 --yes   # 3. remove it all
./restore.sh <archive>              # (optional) put it all back later
```

## salvage.sh

* Resolves `-o` relative to the caller's working directory before archiving from `$HOME`.
* Sets `cleanupPeriodDays: 9999` first, so nothing ages out mid-backup.
* Uses a **denylist** instead of a fragile allowlist so nothing worth keeping is
  silently lost: archives all of `~/.claude/` (including `projects/`, `hooks/`,
  `sessions/`, `jobs/`, `tasks/`, `state/`, `skills/`, `plugins/`, `backups/`,
  `history.jsonl`, `settings*.json`, `CLAUDE.md*`), **all** `~/.claude.json` and
  `~/.claude.json.*` files (`.backup`, `.bak-*`, `.doctor-bak-*`, `.tmp.*`),
  `~/.config/anthropic/`, and macOS Claude Desktop user data under
  `~/Library/Application Support/Claude` (such as `local-agent-mode-sessions` and
  `claude-code-sessions`).
* Skips only regenerable junk (caches, telemetry, daemon/debug logs, and
  embedded Electron/Claude Code binaries).
* Produces a `chmod 600` timestamped `tar.gz` **and a `.sha256` sidecar**, then
  verifies the non-excluded file and symlink count inside the archive matches
  disk before calling it done. Symlinks are preserved as links (not dereferenced).
* `-d user@host:/path` copies the archive to a second machine (a backup on the
  same disk is not a backup).
* `-g you@example.com` additionally GPG-encrypts the archive (`chmod 600`).

## purge.sh

`--dry-run` works standalone without `--yes` (and still verifies `--backup` if
you pass one). Real execution refuses to run until you pass `--yes` and show
it a **checksum-verified** salvage archive (or explicitly accept the risk with
`--i-have-a-backup`). It then:

1. Stops running Claude processes by **exact executable name** (`claude`,
   `claude-code`, `Claude`) or known install path (`/Applications/Claude.app/`,
   `~/.local/share/claude/`), without matching unrelated processes whose command
   line happens to mention `anthropic`.
2. Uninstalls **every known install vector**:
   npm (`@anthropic-ai/claude-code`), Homebrew (formula + Claude Desktop
   cask), pacman/AUR (`claude-code`), apt, native installer
   (`~/.local/bin/claude`, `~/.local/share/claude`), Claude Desktop on macOS
   (including `com.anthropic.claudefordesktop` caches, prefs, HTTPStorages,
   `Saved Application State`, and `Logs/Claude`) and Windows (via WSL paths).
3. Deletes data and config directly without `eval`: `~/.claude/`, all
   `~/.claude.json*`, `~/.config/anthropic`, `~/.cache/claude*` (including
   `claude-cli-nodejs`).

The backup archive itself (and any directory containing it) is explicitly never
touched.

## restore.sh

Verifies the checksum, optionally decrypts (`*.gpg`), and extracts everything
back into `$HOME`, reporting `~/.claude`, `~/.claude.json`, `~/.config/anthropic`,
and `~/Library/Application Support/Claude` when present. After installing Claude
Code and signing in again, `claude --resume` lists your restored sessions.

## Security notes

* The archive is your **complete conversation history** and may contain
  credentials embedded in settings or environment snapshots. `salvage.sh` sets
  `chmod 600` on the archive and sidecar automatically; encrypt it (`-g`) before
  copying it anywhere you don't fully control.
* Scripts are plain bash, no telemetry, no network calls except the `scp`
  you explicitly ask for. Read them — they're short.

## Requirements

bash (3.2+), tar, `sha256sum` or `shasum` (macOS fallback); python3 (only for
the settings freeze); gpg and scp only if you use those options.

## License

MIT
