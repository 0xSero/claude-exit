# Optional network block (Windows)

`block-anthropic.ps1` is a standalone, **opt-in** script for users who want to
block Anthropic network traffic on a Windows workstation after exiting. It is
never called automatically by `salvage.sh`, `purge.sh`, or the Windows exit
scripts.

## Usage

Preview without Administrator privileges:

```powershell
.\optional\block-anthropic.ps1 -DryRun
```

Optionally query ARIN RDAP (`AP-2440`) and RIPEstat live to inspect current
allocations and BGP announcements before applying:

```powershell
.\optional\block-anthropic.ps1 -LiveLookup -DryRun
```

Apply from an **Administrator PowerShell** window:

```powershell
.\optional\block-anthropic.ps1
```

Undo cleanly from an **Administrator PowerShell** window:

```powershell
.\optional\block-anthropic.ps1 -Revert
```

## What it blocks

1. **Windows Firewall (Inbound & Outbound, `Profile=Any`, `Action=Block`)** for
   ARIN-verified `Anthropic, PBC` (`AP-2440`) netblocks:
   - `160.79.104.0/21` (`NET-160-79-104-0-1`)
   - `153.61.0.0/16` (`NET-153-61-0-0-1`)
   - `216.73.216.0/22` (`NET-216-73-216-0-1`, `AWS-ANTHROPIC`)
   - `2607:6bc0::/32` (`NET6-2607-6BC0-1`, `ANTHROPIC-V6`)
2. **Windows `hosts` file (`0.0.0.0` + `::`)** inside a marked
   `# BEGIN ANTHROPIC-EXIT BLOCK` / `# END ANTHROPIC-EXIT BLOCK` section
   (after backing up `hosts` to `%USERPROFILE%\claude-salvage\hosts.backup.<UTC>`).
   Covers `anthropic.com`, `claude.ai`, `claude.com`, `claude.app`, `claude.dev`,
   `clau.de`, `claudeusercontent.com`, `claudemcpclient.com`,
   `claudemcpcontent.com`, `ant.dev`, common subdomains, and exact
   third-party-hosted Anthropic subdomains (`anthropic.auth0.com`,
   `anthropic.com.cdn.cloudflare.net`, `servd-anthropic-website.b-cdn.net`).

## Intentionally excluded

* Shared third-party cloud/CDN/SaaS IP ranges (Cloudflare, GCP, Auth0, Vanta,
  Statuspage, hCaptcha, Sentry, Datadog, Intercom, Statsig) so unrelated sites
  keep working.
* `209.249.57.0/24` — may appear in BGP announcements for `AS60808`, but ARIN
  RDAP assigns it to a third party (Mitel Networks, Inc.), not Anthropic.
