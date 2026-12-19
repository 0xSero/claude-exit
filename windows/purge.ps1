<#
.SYNOPSIS
    Remove Claude Code and Claude Desktop installations and data on Windows.

.DESCRIPTION
    Mirrors purge.sh for Windows. Refuses to run unless you pass -Yes and
    either a checksum-verified salvage archive (-Backup) or -IHaveABackup.
    Use -DryRun first to preview every action without deleting anything.

    The backup archive and its parent directory are explicitly excluded from
    deletion. Project-level CLAUDE.md files inside repositories are never touched.

.EXAMPLE
    .\windows\purge.ps1 -DryRun -Backup .\claude-salvage\claude-salvage-20260101T000000Z.tar.gz -Yes
    .\windows\purge.ps1 -Backup .\claude-salvage\claude-salvage-20260101T000000Z.tar.gz -Sha256 .\claude-salvage\claude-salvage-20260101T000000Z.tar.gz.sha256 -Yes
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Yes,
    [string]$Backup = "",
    [string]$Sha256 = "",
    [switch]$IHaveABackup,
    [string]$UserProfile = $env:USERPROFILE,
    [string]$LocalAppData = $env:LOCALAPPDATA,
    [string]$AppData = $env:APPDATA
)

$ErrorActionPreference = "Stop"

if (-not $Yes -and -not $DryRun) {
    Write-Error "Pass -Yes to confirm (use -DryRun first to preview)."
    exit 1
}

# ---------------------------------------------------------------------------
# 0. Safety gate: verify a salvage archive exists before destroying anything.
# ---------------------------------------------------------------------------
$backupFull = $null
$backupDirFull = $null

if (-not $IHaveABackup) {
    if (-not $Backup) {
        Write-Error "No backup given. Run windows\salvage.ps1 first, then pass -Backup <archive> (or use -IHaveABackup)."
        exit 1
    }
    if (-not (Test-Path -LiteralPath $Backup)) {
        Write-Error "Backup archive not found: $Backup"
        exit 1
    }
    $backupFull = [System.IO.Path]::GetFullPath((Resolve-Path -LiteralPath $Backup).Path)
    $backupDirFull = [System.IO.Path]::GetFullPath((Split-Path -Path $backupFull -Parent))

    $shaFile = if ($Sha256) { $Sha256 } else { "$backupFull.sha256" }
    if (Test-Path -LiteralPath $shaFile) {
        Write-Host "-> verifying backup integrity ..."
        $expectedHash = ((Get-Content -LiteralPath $shaFile -Raw).Trim() -split '\s+')[0].ToLower()
        $actualHash = (Get-FileHash -Path $backupFull -Algorithm SHA256).Hash.ToLower()
        if ($actualHash -ne $expectedHash) {
            Write-Error "Backup checksum FAILED ($actualHash != $expectedHash) - aborting purge."
            exit 1
        }
        Write-Host "  checksum OK: $actualHash"
    } else {
        Write-Warning "No .sha256 sidecar found; verifying archive lists cleanly instead ..."
        $tar = (Get-Command tar.exe -ErrorAction SilentlyContinue).Source
        if (-not $tar) {
            Write-Error "tar.exe not found; cannot verify backup archive."
            exit 1
        }
        & $tar -tzf $backupFull | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Error "Backup archive is unreadable - aborting purge."
            exit 1
        }
    }
}

function Invoke-Action([string]$Description, [scriptblock]$Action) {
    if ($DryRun) {
        Write-Host "  [dry-run] $Description"
    } else {
        Write-Host "  $Description"
        & $Action
    }
}

function Test-OverlapsBackup([string]$TargetPath) {
    if (-not $backupFull) { return $false }
    $full = [System.IO.Path]::GetFullPath($TargetPath)
    return ($full.Equals($backupFull, [System.StringComparison]::OrdinalIgnoreCase) -or
            $full.Equals($backupDirFull, [System.StringComparison]::OrdinalIgnoreCase) -or
            $full.StartsWith($backupDirFull + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) -or
            $backupDirFull.StartsWith($full + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase))
}

# ---------------------------------------------------------------------------
# 1. Stop running Claude processes
# ---------------------------------------------------------------------------
Write-Host "-> stopping Claude processes ..."
$procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.Id -ne $PID -and $_.ProcessName -match '^(claude|claude-code|anthropic)'
})
if ($procs.Count -gt 0) {
    foreach ($p in $procs) {
        Invoke-Action "stop PID $($p.Id) ($($p.ProcessName))" {
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        }
    }
    if (-not $DryRun) { Start-Sleep -Seconds 2 }
} else {
    Write-Host "  none running."
}

# ---------------------------------------------------------------------------
# 2. Uninstall known Windows package vectors
# ---------------------------------------------------------------------------
Write-Host "-> uninstalling packages ..."

$pkgs = @(Get-AppxPackage *Claude* -ErrorAction SilentlyContinue)
foreach ($pkg in $pkgs) {
    Invoke-Action "Remove-AppxPackage $($pkg.PackageFullName)" {
        Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop
    }
}

if (Get-Command npm -ErrorAction SilentlyContinue) {
    $npmList = (npm ls -g --depth=0 2>$null | Out-String)
    if ($npmList -match 'anthropic-ai/claude-code') {
        Invoke-Action "npm uninstall -g @anthropic-ai/claude-code" {
            npm uninstall -g @anthropic-ai/claude-code
        }
    }
}

# ---------------------------------------------------------------------------
# 3. Remove binaries, caches, configs, and leftover directories
# ---------------------------------------------------------------------------
Write-Host "-> removing data, binaries, and caches ..."
$targets = New-Object System.Collections.Generic.List[string]
$staticTargets = @(
    (Join-Path $UserProfile ".local\bin\claude.exe"),
    (Join-Path $UserProfile ".local\bin\claude"),
    (Join-Path $UserProfile ".local\share\claude"),
    (Join-Path $UserProfile ".claude\local"),
    (Join-Path $UserProfile ".claude"),
    (Join-Path $UserProfile ".claude.json"),
    (Join-Path $UserProfile ".claude.json.backup"),
    (Join-Path $UserProfile ".cache\claude"),
    (Join-Path $UserProfile ".cache\claude-code"),
    (Join-Path $UserProfile ".cache\claude-cli-nodejs"),
    (Join-Path $UserProfile ".config\anthropic"),
    (Join-Path $LocalAppData "claude-cli-nodejs"),
    (Join-Path $LocalAppData "Claude-3p"),
    (Join-Path $LocalAppData "AnthropicClaude"),
    (Join-Path $AppData "Claude")
)
foreach ($t in $staticTargets) { $targets.Add($t) }

Get-ChildItem -LiteralPath $UserProfile -Filter ".claude.json.backup.*" -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
    $targets.Add($_.FullName)
}
$packagesRoot = Join-Path $LocalAppData "Packages"
if (Test-Path -LiteralPath $packagesRoot) {
    Get-ChildItem -LiteralPath $packagesRoot -Directory -Filter "Claude_*" -ErrorAction SilentlyContinue | ForEach-Object {
        $targets.Add($_.FullName)
    }
}

foreach ($t in ($targets | Select-Object -Unique)) {
    if (-not (Test-Path -LiteralPath $t)) { continue }
    if (Test-OverlapsBackup $t) {
        Write-Host "  skipping backup path: $t"
        continue
    }
    Invoke-Action "remove $t" {
        Remove-Item -LiteralPath $t -Recurse -Force
    }
}

Write-Host ""
if ($DryRun) {
    Write-Host "DRY RUN complete. Re-run without -DryRun (and with -Yes) to execute."
} else {
    Write-Host "Purge complete. Your history lives on only in the backup archive - guard it well."
}
