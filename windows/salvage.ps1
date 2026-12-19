<#
.SYNOPSIS
    Back up Claude Code and Claude Desktop data on Windows before purging.

.DESCRIPTION
    Mirrors salvage.sh for native Windows installations, including both
    Claude Code CLI (%USERPROFILE%\.claude, %USERPROFILE%\.claude.json*) and
    Claude Desktop (both MSIX/Microsoft Store packages under
    %LOCALAPPDATA%\Packages\Claude_* and non-MSIX %APPDATA%\Claude).

    No Claude software is modified or removed by this script (except raising
    cleanupPeriodDays to 9999 in settings.json when absent or < 365).

.EXAMPLE
    .\windows\salvage.ps1
    .\windows\salvage.ps1 -OutDir D:\backups\claude-salvage
#>
[CmdletBinding()]
param(
    [string]$OutDir = (Join-Path (Get-Location).Path "claude-salvage"),
    [string]$UserProfile = $env:USERPROFILE,
    [string]$LocalAppData = $env:LOCALAPPDATA,
    [string]$AppData = $env:APPDATA
)

$ErrorActionPreference = "Stop"

$tar = (Get-Command tar.exe -ErrorAction SilentlyContinue).Source
if (-not $tar) {
    Write-Error "tar.exe not found (built into Windows 10/11)."
    exit 1
}

$claudeDir = Join-Path $UserProfile ".claude"
$claudeJson = Join-Path $UserProfile ".claude.json"
$cliCacheDir = Join-Path $LocalAppData "claude-cli-nodejs"
$roamingDesktopDir = Join-Path $AppData "Claude"
$msixPackages = @()
$packagesRoot = Join-Path $LocalAppData "Packages"
if (Test-Path -LiteralPath $packagesRoot) {
    $msixPackages = @(Get-ChildItem -LiteralPath $packagesRoot -Directory -Filter "Claude_*" -ErrorAction SilentlyContinue)
}

if (-not (Test-Path -LiteralPath $claudeDir) -and
    -not (Test-Path -LiteralPath $claudeJson) -and
    -not (Test-Path -LiteralPath $cliCacheDir) -and
    -not (Test-Path -LiteralPath $roamingDesktopDir) -and
    ($msixPackages.Count -eq 0)) {
    Write-Error "No Claude data found under $UserProfile, $LocalAppData, or $AppData - nothing to salvage."
    exit 1
}

$stamp = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

# Restrict backup directory permissions to the current user (chmod 700 equivalent)
$currentUser = "$env:USERDOMAIN\$env:USERNAME"
icacls $OutDir /inheritance:r /grant:r "${currentUser}:(OI)(CI)F" | Out-Null

# ---------------------------------------------------------------------------
# 1. Freeze the 30-day transcript reaper in .claude\settings.json
# ---------------------------------------------------------------------------
$settingsPath = Join-Path $claudeDir "settings.json"
if (Test-Path -LiteralPath $settingsPath) {
    try {
        $cfg = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
        $currentDays = $null
        if ($cfg.PSObject.Properties.Name -contains "cleanupPeriodDays") {
            $currentDays = $cfg.cleanupPeriodDays
        }
        if ($null -eq $currentDays -or [int]$currentDays -lt 365) {
            if ($null -eq $currentDays) {
                $cfg | Add-Member -NotePropertyName "cleanupPeriodDays" -NotePropertyValue 9999
            } else {
                $cfg.cleanupPeriodDays = 9999
            }
            $jsonOut = $cfg | ConvertTo-Json -Depth 32
            [System.IO.File]::WriteAllText($settingsPath, $jsonOut, (New-Object System.Text.UTF8Encoding($false)))
            Write-Host "-> raised cleanupPeriodDays ($currentDays -> 9999)"
        }
    } catch {
        Write-Warning "Could not update $settingsPath (continuing): $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# 2. Stage worth-keeping data (skipping pure regenerable Chromium caches)
# ---------------------------------------------------------------------------
$stage = Join-Path $OutDir "_stage-$stamp"
New-Item -ItemType Directory -Path $stage -Force | Out-Null

$skipDesktopDirs = @(
    "Cache", "Code Cache", "GPUCache", "DawnGraphiteCache",
    "DawnWebGPUCache", "blob_storage", "Crashpad", "Shared Dictionary"
)

function Copy-DesktopDir([string]$Source, [string]$Dest) {
    New-Item -ItemType Directory -Path $Dest -Force | Out-Null
    Get-ChildItem -LiteralPath $Source -Force | ForEach-Object {
        if ($_.PSIsContainer -and ($skipDesktopDirs -contains $_.Name)) {
            Write-Host "  skip cache dir: $($_.Name)"
        } else {
            Copy-Item -LiteralPath $_.FullName -Destination $Dest -Recurse -Force
        }
    }
}

try {
    # Claude Code home directory items
    $homeStage = Join-Path $stage "claude-home"
    if (Test-Path -LiteralPath $claudeDir) {
        $claudeItems = @(
            "projects", "history.jsonl", "settings.json", "settings.local.json",
            "CLAUDE.md", "file-history", "paste-cache", "session-env",
            "shell-snapshots", "todos", "skills", "plugins", "hooks", "backups"
        )
        $claudeDst = Join-Path $homeStage ".claude"
        foreach ($item in $claudeItems) {
            $src = Join-Path $claudeDir $item
            if (Test-Path -LiteralPath $src) {
                New-Item -ItemType Directory -Path $claudeDst -Force | Out-Null
                Copy-Item -LiteralPath $src -Destination $claudeDst -Recurse -Force
            }
        }
    }

    # .claude.json and .claude.json.backup*
    foreach ($f in @($claudeJson, "$claudeJson.backup")) {
        if (Test-Path -LiteralPath $f) {
            New-Item -ItemType Directory -Path $homeStage -Force | Out-Null
            Copy-Item -LiteralPath $f -Destination $homeStage -Force
        }
    }
    Get-ChildItem -LiteralPath $UserProfile -Filter ".claude.json.backup.*" -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
        New-Item -ItemType Directory -Path $homeStage -Force | Out-Null
        Copy-Item -LiteralPath $_.FullName -Destination $homeStage -Force
    }

    # Claude Desktop (MSIX / Microsoft Store packages)
    foreach ($pkg in $msixPackages) {
        $pkgRoaming = Join-Path $pkg.FullName "LocalCache\Roaming\Claude"
        $pkgSettings = Join-Path $pkg.FullName "Settings"
        if (Test-Path -LiteralPath $pkgRoaming) {
            Write-Host "-> staging MSIX data: $($pkg.Name)"
            Copy-DesktopDir -Source $pkgRoaming -Dest (Join-Path $stage "desktop-msix\$($pkg.Name)\roaming-claude")
        }
        if (Test-Path -LiteralPath $pkgSettings) {
            $dst = Join-Path $stage "desktop-msix\$($pkg.Name)\settings"
            New-Item -ItemType Directory -Path $dst -Force | Out-Null
            Get-ChildItem -LiteralPath $pkgSettings -Force -ErrorAction SilentlyContinue | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination $dst -Recurse -Force
            }
        }
    }

    # Claude Desktop (non-MSIX %APPDATA%\Claude)
    if (Test-Path -LiteralPath $roamingDesktopDir) {
        Write-Host "-> staging non-MSIX Claude Desktop data"
        Copy-DesktopDir -Source $roamingDesktopDir -Dest (Join-Path $stage "desktop-roaming-claude")
    }

    # Claude Code CLI cache
    if (Test-Path -LiteralPath $cliCacheDir) {
        Write-Host "-> staging claude-cli-nodejs"
        Copy-Item -LiteralPath $cliCacheDir -Destination (Join-Path $stage "claude-cli-nodejs") -Recurse -Force
    }

    $stagedFiles = @(Get-ChildItem -LiteralPath $stage -Recurse -File -Force)
    $expectedCount = $stagedFiles.Count
    if ($expectedCount -eq 0) {
        throw "Nothing found to back up."
    }

    # -----------------------------------------------------------------------
    # 3. Archive + SHA-256 sidecar + verify file count and checksum
    # -----------------------------------------------------------------------
    $archiveName = "claude-salvage-$stamp.tar.gz"
    $archivePath = Join-Path $OutDir $archiveName
    Write-Host "-> archiving $expectedCount file(s) ..."
    & $tar -czf $archivePath -C $stage .
    if ($LASTEXITCODE -ne 0) {
        throw "tar failed with exit code $LASTEXITCODE"
    }

    icacls $archivePath /inheritance:r /grant:r "${currentUser}:F" | Out-Null

    $hash = (Get-FileHash -Path $archivePath -Algorithm SHA256).Hash.ToLower()
    $shaPath = "$archivePath.sha256"
    "$hash  $archiveName" | Set-Content -Path $shaPath -NoNewline -Encoding ascii
    icacls $shaPath /inheritance:r /grant:r "${currentUser}:F" | Out-Null

    $entries = @(& $tar -tzf $archivePath)
    if ($LASTEXITCODE -ne 0) {
        throw "tar verification failed with exit code $LASTEXITCODE"
    }
    $inArchive = @($entries | Where-Object { $_ -notmatch '/$' -and $_ -ne '.' -and $_ -ne './' }).Count
    Write-Host "-> files staged: $expectedCount | files in archive: $inArchive"
    if ($inArchive -lt $expectedCount) {
        throw "Archive is missing files ($inArchive < $expectedCount) - DO NOT purge."
    }

    $verifyHash = (Get-FileHash -Path $archivePath -Algorithm SHA256).Hash.ToLower()
    if ($verifyHash -ne $hash) {
        throw "SHA-256 verification mismatch - DO NOT purge."
    }

    $archiveMB = [math]::Round(((Get-Item -LiteralPath $archivePath).Length / 1MB), 2)
    Write-Host ""
    Write-Host "DONE. Archive: $archivePath ($archiveMB MB)"
    Write-Host "SHA-256 sidecar: $shaPath"
    Write-Host "SHA-256: $hash"
    Write-Host "Keep it somewhere safe - encrypt before copying off this machine."
} finally {
    if (Test-Path -LiteralPath $stage) {
        Remove-Item -LiteralPath $stage -Recurse -Force
    }
}
