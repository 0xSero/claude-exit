<#
.SYNOPSIS
    Restore a salvaged Windows Claude backup archive created by windows\salvage.ps1.

.DESCRIPTION
    Verifies the .sha256 sidecar (if present), extracts the archive into a
    temporary directory, and restores Claude Code and Claude Desktop data back
    into their matching Windows paths.

.EXAMPLE
    .\windows\restore.ps1 .\claude-salvage\claude-salvage-20260101T000000Z.tar.gz
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Archive,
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

if (-not (Test-Path -LiteralPath $Archive)) {
    Write-Error "Archive not found: $Archive"
    exit 1
}

$archiveFull = (Resolve-Path -LiteralPath $Archive).Path
$shaFile = "$archiveFull.sha256"
if (Test-Path -LiteralPath $shaFile) {
    Write-Host "-> verifying checksum ..."
    $expectedHash = ((Get-Content -LiteralPath $shaFile -Raw).Trim() -split '\s+')[0].ToLower()
    $actualHash = (Get-FileHash -Path $archiveFull -Algorithm SHA256).Hash.ToLower()
    if ($actualHash -ne $expectedHash) {
        Write-Error "Checksum FAILED ($actualHash != $expectedHash) - aborting restore."
        exit 1
    }
    Write-Host "  checksum OK."
}

$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("claude-restore-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

try {
    Write-Host "-> extracting archive ..."
    & $tar -xzf $archiveFull -C $tempDir
    if ($LASTEXITCODE -ne 0) {
        throw "tar extraction failed with exit code $LASTEXITCODE"
    }

    $restored = New-Object System.Collections.Generic.List[string]

    # Claude Code home (.claude, .claude.json*)
    $homeSrc = Join-Path $tempDir "claude-home"
    if (Test-Path -LiteralPath $homeSrc) {
        New-Item -ItemType Directory -Path $UserProfile -Force | Out-Null
        Get-ChildItem -LiteralPath $homeSrc -Force | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $UserProfile -Recurse -Force
        }
        $restored.Add($UserProfile)
    }

    # Claude Desktop MSIX packages
    $msixRoot = Join-Path $tempDir "desktop-msix"
    if (Test-Path -LiteralPath $msixRoot) {
        Get-ChildItem -LiteralPath $msixRoot -Directory | ForEach-Object {
            $pkgName = $_.Name
            $roamingSrc = Join-Path $_.FullName "roaming-claude"
            if (Test-Path -LiteralPath $roamingSrc) {
                $dst = Join-Path $LocalAppData "Packages\$pkgName\LocalCache\Roaming\Claude"
                New-Item -ItemType Directory -Path $dst -Force | Out-Null
                Get-ChildItem -LiteralPath $roamingSrc -Force | ForEach-Object {
                    Copy-Item -LiteralPath $_.FullName -Destination $dst -Recurse -Force
                }
                $restored.Add($dst)
            }
            $settingsSrc = Join-Path $_.FullName "settings"
            if (Test-Path -LiteralPath $settingsSrc) {
                $dst = Join-Path $LocalAppData "Packages\$pkgName\Settings"
                New-Item -ItemType Directory -Path $dst -Force | Out-Null
                Get-ChildItem -LiteralPath $settingsSrc -Force | ForEach-Object {
                    Copy-Item -LiteralPath $_.FullName -Destination $dst -Recurse -Force
                }
                $restored.Add($dst)
            }
        }
    }

    # Claude Desktop non-MSIX
    $desktopSrc = Join-Path $tempDir "desktop-roaming-claude"
    if (Test-Path -LiteralPath $desktopSrc) {
        $dst = Join-Path $AppData "Claude"
        New-Item -ItemType Directory -Path $dst -Force | Out-Null
        Get-ChildItem -LiteralPath $desktopSrc -Force | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $dst -Recurse -Force
        }
        $restored.Add($dst)
    }

    # CLI cache
    $cliSrc = Join-Path $tempDir "claude-cli-nodejs"
    if (Test-Path -LiteralPath $cliSrc) {
        $dst = Join-Path $LocalAppData "claude-cli-nodejs"
        New-Item -ItemType Directory -Path $dst -Force | Out-Null
        Get-ChildItem -LiteralPath $cliSrc -Force | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $dst -Recurse -Force
        }
        $restored.Add($dst)
    }

    Write-Host ""
    Write-Host "DONE. Restored:"
    foreach ($r in $restored) {
        Write-Host "  $r"
    }
} finally {
    if (Test-Path -LiteralPath $tempDir) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force
    }
}
