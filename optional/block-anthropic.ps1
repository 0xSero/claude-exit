<#
.SYNOPSIS
    Optional: block Anthropic, PBC IP ranges in Windows Firewall and
    Anthropic/Claude domains in the Windows hosts file.

.DESCRIPTION
    Standalone, strictly opt-in script — never called by purge.sh or purge.ps1.
    Run from an elevated (Administrator) PowerShell prompt to apply or revert.
    Use -DryRun without elevation to preview changes.

    IP ranges verified via ARIN RDAP entity AP-2440 (Anthropic, PBC):
      - 160.79.104.0/21   (NET-160-79-104-0-1)
      - 153.61.0.0/16     (NET-153-61-0-0-1)
      - 216.73.216.0/22   (NET-216-73-216-0-1, AWS-ANTHROPIC)
      - 2607:6bc0::/32    (NET6-2607-6BC0-1, ANTHROPIC-V6)

    Shared third-party ranges (Cloudflare, GCP, Auth0, Vanta, Statuspage,
    hCaptcha, Sentry, Datadog, Intercom, Statsig, and Mitel Networks'
    209.249.57.0/24 which AS60808 may announce) are intentionally NOT blocked
    by IP to avoid breaking unrelated traffic.

.EXAMPLE
    .\optional\block-anthropic.ps1 -DryRun
    .\optional\block-anthropic.ps1 -LiveLookup -DryRun
    .\optional\block-anthropic.ps1
    .\optional\block-anthropic.ps1 -Revert
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Revert,
    [switch]$LiveLookup,
    [string]$HostsPath = "$env:SystemRoot\System32\drivers\etc\hosts",
    [string]$BackupDir = (Join-Path $env:USERPROFILE "claude-salvage")
)

$ErrorActionPreference = "Stop"

if (-not $DryRun) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Write-Error "Must be run as Administrator (or pass -DryRun to preview). No changes were made."
        exit 1
    }
}

$beginMarker = "# BEGIN ANTHROPIC-EXIT BLOCK"
$endMarker   = "# END ANTHROPIC-EXIT BLOCK"

$ruleNames = @(
    "Anthropic-Exit-Block-IPv4-Out",
    "Anthropic-Exit-Block-IPv4-In",
    "Anthropic-Exit-Block-IPv6-Out",
    "Anthropic-Exit-Block-IPv6-In"
)

$ipv4Ranges = @(
    "160.79.104.0/21",
    "153.61.0.0/16",
    "216.73.216.0/22"
)

$ipv6Ranges = @(
    "2607:6bc0::/32"
)

$domains = @(
    # anthropic.com
    "anthropic.com", "www.anthropic.com", "api.anthropic.com",
    "console.anthropic.com", "docs.anthropic.com", "status.anthropic.com",
    "support.anthropic.com", "privacy.anthropic.com", "trust.anthropic.com",
    "assets-proxy.anthropic.com", "statsig.anthropic.com",
    "mcp-proxy.anthropic.com", "billing.anthropic.com", "account.anthropic.com",
    "careers.anthropic.com", "research.anthropic.com", "news.anthropic.com",
    "www-cdn.anthropic.com", "cdn.anthropic.com",
    # exact third-party-hosted Anthropic subdomains
    "anthropic.auth0.com",
    "anthropic.com.cdn.cloudflare.net",
    "servd-anthropic-website.b-cdn.net",
    # claude.ai
    "claude.ai", "www.claude.ai", "a.claude.ai", "api.claude.ai",
    "console.claude.ai", "downloads.claude.ai", "status.claude.ai",
    "cdn.claude.ai", "assets.claude.ai", "m.claude.ai", "bridge.claude.ai",
    # claude.com
    "claude.com", "www.claude.com", "api.claude.com", "platform.claude.com",
    "console.claude.com", "code.claude.com", "docs.claude.com",
    "status.claude.com", "support.claude.com", "mcp.claude.com",
    "downloads.claude.com", "cdn.claude.com",
    # other Anthropic-owned domains
    "claude.app", "www.claude.app",
    "claude.dev", "www.claude.dev",
    "clau.de", "www.clau.de",
    "claudeusercontent.com", "www.claudeusercontent.com",
    "claudemcpclient.com", "www.claudemcpclient.com",
    "claudemcpcontent.com", "www.claudemcpcontent.com",
    "ant.dev", "www.ant.dev"
) | Select-Object -Unique

if ($LiveLookup) {
    Write-Host "-> Querying ARIN RDAP entity AP-2440 and RIPEstat (read-only audit) ..."
    $entity = Invoke-RestMethod -Uri "https://rdap.arin.net/registry/entity/AP-2440" -Headers @{ "User-Agent" = "claude-exit" }
    foreach ($net in @($entity.networks)) {
        $cidrs = ($net.cidr0_cidrs | ForEach-Object { "$($_.v4prefix)$($_.v6prefix)/$($_.length)" }) -join ", "
        Write-Host "  RDAP NET: $($net.handle) | $cidrs"
    }
    foreach ($an in @($entity.autnums)) {
        $asn = "AS$($an.startAutnum)"
        $bgp = Invoke-RestMethod -Uri "https://stat.ripe.net/data/announced-prefixes/data.json?resource=$asn" -Headers @{ "User-Agent" = "claude-exit" }
        $pfxs = @($bgp.data.prefixes | Select-Object -ExpandProperty prefix | Sort-Object -Unique)
        Write-Host "  BGP  ASN: $asn ($($an.name)) -> $($pfxs.Count) prefix(es): $($pfxs -join ', ')"
    }
    Write-Host "  NOTE: verify any newly announced prefix in RDAP before adding it; do not block third-party nets."
}

function Remove-BlockSection([string]$Content) {
    $pattern = "(?s)\r?\n?$([regex]::Escape($beginMarker)).*?$([regex]::Escape($endMarker))\r?\n?"
    return ([regex]::Replace($Content, $pattern, "`r`n")).TrimEnd() + "`r`n"
}

if ($DryRun) {
    Write-Host "-> DRY RUN (no changes will be made)"
    if ($Revert) {
        Write-Host "  [dry-run] would remove firewall rules: $($ruleNames -join ', ')"
        Write-Host "  [dry-run] would remove $beginMarker .. $endMarker section from $HostsPath"
    } else {
        Write-Host "  [dry-run] would back up $HostsPath to $BackupDir"
        Write-Host "  [dry-run] would add $($domains.Count) domains (IPv4 + IPv6) to $HostsPath"
        Write-Host "  [dry-run] would block IPv4 CIDRs (In/Out, Profile=Any): $($ipv4Ranges -join ', ')"
        Write-Host "  [dry-run] would block IPv6 CIDRs (In/Out, Profile=Any): $($ipv6Ranges -join ', ')"
        Write-Host "  [dry-run] would run ipconfig /flushdns"
    }
    exit 0
}

# Remove existing rules first (idempotent for both apply and revert)
Write-Host "-> Removing any existing Anthropic-Exit firewall rules ..."
foreach ($name in $ruleNames) {
    Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
}

# Back up hosts file before editing
New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
$stamp = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
$hostsBackup = Join-Path $BackupDir "hosts.backup.$stamp"
Copy-Item -LiteralPath $HostsPath -Destination $hostsBackup -Force
Write-Host "-> Backed up hosts file to: $hostsBackup"

$rawHosts = Get-Content -LiteralPath $HostsPath -Raw
$cleanHosts = Remove-BlockSection $rawHosts

if ($Revert) {
    [System.IO.File]::WriteAllText($HostsPath, $cleanHosts, (New-Object System.Text.UTF8Encoding($false)))
    ipconfig /flushdns | Out-Null
    Write-Host "REVERTED: removed Anthropic-Exit firewall rules and hosts block section."
    exit 0
}

# 1. Update hosts file inside marked section
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add($beginMarker)
$lines.Add("# Added $stamp by block-anthropic.ps1")
foreach ($d in $domains) {
    $lines.Add("0.0.0.0 $d")
    $lines.Add(":: $d")
}
$lines.Add($endMarker)

$newHosts = $cleanHosts.TrimEnd() + "`r`n`r`n" + ($lines -join "`r`n") + "`r`n"
[System.IO.File]::WriteAllText($HostsPath, $newHosts, (New-Object System.Text.UTF8Encoding($false)))
Write-Host "-> Added $($domains.Count) domains (IPv4 + IPv6) to $HostsPath"

# 2. Add Windows Firewall block rules (Inbound & Outbound, all profiles)
New-NetFirewallRule -DisplayName "Anthropic-Exit-Block-IPv4-Out" -Direction Outbound -Action Block -RemoteAddress $ipv4Ranges -Profile Any -Enabled True | Out-Null
New-NetFirewallRule -DisplayName "Anthropic-Exit-Block-IPv4-In"  -Direction Inbound  -Action Block -RemoteAddress $ipv4Ranges -Profile Any -Enabled True | Out-Null
New-NetFirewallRule -DisplayName "Anthropic-Exit-Block-IPv6-Out" -Direction Outbound -Action Block -RemoteAddress $ipv6Ranges -Profile Any -Enabled True | Out-Null
New-NetFirewallRule -DisplayName "Anthropic-Exit-Block-IPv6-In"  -Direction Inbound  -Action Block -RemoteAddress $ipv6Ranges -Profile Any -Enabled True | Out-Null
Write-Host "-> Added 4 Windows Firewall Block rules (IPv4/IPv6, In/Out, Profile=Any)"

# 3. Flush DNS cache
ipconfig /flushdns | Out-Null
Write-Host "-> Flushed DNS cache"

# 4. Read-back verification
Write-Host "`n=== VERIFICATION ==="
Get-NetFirewallRule -DisplayName "Anthropic-Exit-Block-*" | ForEach-Object {
    $af = $_ | Get-NetFirewallAddressFilter
    Write-Host ("{0,-32} | {1,-8} | {2,-5} | Enabled={3} | Remote={4}" -f $_.DisplayName, $_.Direction, $_.Action, $_.Enabled, ($af.RemoteAddress -join ", "))
}
foreach ($testDomain in @("anthropic.com", "api.anthropic.com", "claude.ai", "downloads.claude.ai")) {
    try {
        $resolved = (Resolve-DnsName -Name $testDomain -Type A -ErrorAction Stop | Select-Object -ExpandProperty IPAddress) -join ", "
        Write-Host "DNS check $testDomain -> $resolved"
    } catch {
        Write-Host "DNS check $testDomain -> blocked/failed ($($_.Exception.Message))"
    }
}
Write-Host "`nDONE. Run with -Revert from an elevated PowerShell prompt to undo."
