# SPDX-License-Identifier: AGPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
# Project KONGOR V (https://github.com/guccid0nut/PKV)

<#
.SYNOPSIS
    Reverts injected override files from their .bak backups back to active status in games/client/override/.

.DESCRIPTION
    Non-Destructive Rollback Protocol:
    1. Restores the latest .bak file back to the active working filename.
    2. Shifts older backups (.bak_old -> .bak, .bak_old2 -> .bak_old, etc.) up one generation.
    3. If -All is specified, scans games/client/override/ for all *.bak files and restores them all.
    4. If -RestoreArchive is specified, restores the .s2z.bak archive snapshot.

.PARAMETER RelativePath
    Path relative to games/client/override/ (e.g. "ui/fe2/main_v2.interface").

.PARAMETER All
    Reverts ALL *.bak files in games/client/override/ back to active status.

.PARAMETER RestoreArchive
    Restores the target .s2z archive from its .s2z.bak snapshot.

.PARAMETER DryRun
    Simulates the rollback without modifying any files.

.EXAMPLE
    .\scripts\vfs\revert_injected_override.ps1 -RelativePath "ui/fe2/main_v2.interface"
    .\scripts\vfs\revert_injected_override.ps1 -All
    .\scripts\vfs\revert_injected_override.ps1 -All -RestoreArchive
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$RelativePath = "",

    [Parameter(Mandatory = $false)]
    [string]$TargetArchive = "resources99.s2z",

    [switch]$All,
    [switch]$RestoreArchive,
    [switch]$AllowUnverifiedArchiveBackup,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$OverrideDir = Join-Path $RepoRoot "games\client\override"
$ClientGameDir = Join-Path $RepoRoot "games\client\game"
$ServerGameDir = Join-Path $RepoRoot "games\server\game"

$auditLedgerModule = Join-Path $PSScriptRoot "..\lib\KongorAuditLedger.psm1"
if (Test-Path -LiteralPath $auditLedgerModule) {
    Import-Module $auditLedgerModule -Force -DisableNameChecking
}

function Test-BackupSidecarManifest {
    # satisfies: #110 (s2z-backup-sidecar-manifest)
    param(
        [Parameter(Mandatory = $true)][string]$BackupPath,
        [switch]$RequireSidecar
    )
    $metaPath = "$BackupPath.meta.json"
    if (-not (Test-Path -LiteralPath $metaPath)) {
        if ($RequireSidecar -and -not $AllowUnverifiedArchiveBackup) {
            if (Get-Command Write-KongorAuditRecord -ErrorAction SilentlyContinue) {
                [void](Write-KongorAuditRecord -Action "revert_injected_override" -Target $BackupPath -Status "refused" -Reason "Missing required .meta.json sidecar manifest for archive backup")
            }
            throw "[UNVERIFIED ARCHIVE BACKUP BLOCKED] Archive backup '$BackupPath' has no sidecar manifest ('$metaPath'). Refusing blind restore to prevent stale archive data loss. Verify archive size/hash manually before passing -AllowUnverifiedArchiveBackup."
        }
        return $true
    }
    $metaObj = [System.IO.File]::ReadAllText($metaPath) | ConvertFrom-Json
    $actualHash = (Get-FileHash -LiteralPath $BackupPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $expectedHash = ([string]$metaObj.sha256).ToLowerInvariant()
    $actualLen = [long](Get-Item -LiteralPath $BackupPath).Length
    $expectedLen = [long]$metaObj.byteLength
    if ($actualHash -ne $expectedHash -or $actualLen -ne $expectedLen) {
        if (Get-Command Write-KongorAuditRecord -ErrorAction SilentlyContinue) {
            [void](Write-KongorAuditRecord -Action "revert_injected_override" -Target $BackupPath -Status "refused" -Reason "Backup sidecar SHA-256 mismatch (expected=$expectedHash actual=$actualHash)")
        }
        throw "[BACKUP TAMPER DETECTED] Backup '$BackupPath' failed SHA-256 sidecar verification against '$metaPath' (expected sha256=$expectedHash bytes=$expectedLen, actual sha256=$actualHash bytes=$actualLen). Inspect backup generations (.bak_old*) before restoring."
    }
    Write-Host "  [SIDECAR-OK] Verified SHA-256 sidecar manifest for $(Split-Path $BackupPath -Leaf) ($($actualHash.Substring(0, 12))...)" -ForegroundColor DarkCyan
    return $true
}

Write-Host "================================================================================" -ForegroundColor Cyan
Write-Host " [KONGOR SAFE REVERT PROTOCOL: OVERRIDE RESTORATION]" -ForegroundColor Cyan
Write-Host "================================================================================" -ForegroundColor Cyan

function Revert-SingleFile {
    param(
        [string]$TargetDiskFile,
        [string]$DisplayName
    )

    $b0 = "$TargetDiskFile.bak"
    $b1 = "$TargetDiskFile.bak_old"
    $b2 = "$TargetDiskFile.bak_old2"
    $b3 = "$TargetDiskFile.bak_old3"
    $b4 = "$TargetDiskFile.bak_old4"

    if (-not (Test-Path -LiteralPath $b0)) {
        Write-Warning "No .bak backup found for: $DisplayName (Looking for $b0)"
        return $false
    }

    [void](Test-BackupSidecarManifest -BackupPath $b0)

    if ($DryRun) {
        Write-Host "  [DRY-RUN] Would restore: $b0 -> $TargetDiskFile" -ForegroundColor Magenta
        if (Test-Path -LiteralPath $b1) { Write-Host "  [DRY-RUN] Would shift: $b1 -> $b0" -ForegroundColor Magenta }
        return $true
    }

    # If the active file currently exists, move it out of the way to .active_prev to prevent overwrite loss
    if (Test-Path -LiteralPath $TargetDiskFile) {
        $conflictBackup = "$TargetDiskFile.active_prev"
        Move-Item -LiteralPath $TargetDiskFile -Destination $conflictBackup -Force
        Write-Host "  [PRESERVE] Existing active file preserved to: $conflictBackup" -ForegroundColor DarkYellow
    }

    # Restore .bak -> active file (and clean consumed .bak.meta.json before shifting older generations)
    Move-Item -LiteralPath $b0 -Destination $TargetDiskFile -Force
    if (Test-Path -LiteralPath "$b0.meta.json") {
        Remove-Item -LiteralPath "$b0.meta.json" -Force -ErrorAction SilentlyContinue
    }
    Write-Host "  [RESTORED] Restored active file: $DisplayName" -ForegroundColor Green

    # Shift older backups up (including .meta.json sidecars)
    if (Test-Path -LiteralPath $b1) {
        Move-Item -LiteralPath $b1 -Destination $b0 -Force
        if (Test-Path -LiteralPath "$b1.meta.json") { Move-Item -LiteralPath "$b1.meta.json" -Destination "$b0.meta.json" -Force }
        Write-Host "  [<] Shifted .bak_old  -> .bak" -ForegroundColor DarkGray
    }
    if (Test-Path -LiteralPath $b2) {
        Move-Item -LiteralPath $b2 -Destination $b1 -Force
        if (Test-Path -LiteralPath "$b2.meta.json") { Move-Item -LiteralPath "$b2.meta.json" -Destination "$b1.meta.json" -Force }
        Write-Host "  [<] Shifted .bak_old2 -> .bak_old" -ForegroundColor DarkGray
    }
    if (Test-Path -LiteralPath $b3) {
        Move-Item -LiteralPath $b3 -Destination $b2 -Force
        if (Test-Path -LiteralPath "$b3.meta.json") { Move-Item -LiteralPath "$b3.meta.json" -Destination "$b2.meta.json" -Force }
        Write-Host "  [<] Shifted .bak_old3 -> .bak_old2" -ForegroundColor DarkGray
    }
    if (Test-Path -LiteralPath $b4) {
        Move-Item -LiteralPath $b4 -Destination $b3 -Force
        if (Test-Path -LiteralPath "$b4.meta.json") { Move-Item -LiteralPath "$b4.meta.json" -Destination "$b3.meta.json" -Force }
        Write-Host "  [<] Shifted .bak_old4 -> .bak_old3" -ForegroundColor DarkGray
    }

    # Transaction log
    $logsDir = Join-Path $RepoRoot "logs"
    if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Path $logsDir -Force | Out-Null }
    $histLog = Join-Path $logsDir "injection_history.log"
    $timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $logLine = "[$timestamp] REVERT: $DisplayName restored from $b0"
    try {
        Add-Content -LiteralPath $histLog -Value $logLine -Encoding utf8
    } catch {
        Write-Warning "Failed to append revert entry to '${histLog}': $($_.Exception.Message)"
    }
    if (Get-Command Write-KongorAuditRecord -ErrorAction SilentlyContinue) {
        [void](Write-KongorAuditRecord -Action "revert_injected_override" -Target $DisplayName -Status "allowed" -Reason "Restored $DisplayName from verified backup $b0")
    }

    # Sync transaction with assets.db
    $syncScript = Join-Path $RepoRoot "tools\assetdb\sync_record.py"
    if (Test-Path -LiteralPath $syncScript) {
        $syncArgs = @($syncScript, "--vpath", $DisplayName, "--action", "REVERT", "--backup-file", $b0)
        & python @syncArgs 2>$null
        if ($LASTEXITCODE -eq 0) {
            Write-Host "  [DB] Revert transaction logged in assets.db." -ForegroundColor DarkCyan
        }
    }

    return $true
}

$revertedCount = 0

if ($All) {
    Write-Host "[MODE] Scanning override directory for all *.bak backup files..." -ForegroundColor Yellow
    $bakFiles = Get-ChildItem -Path $OverrideDir -Recurse -File | Where-Object { $_.Name -like "*.bak" -and $_.Name -notlike "*.bak_old*" }
    
    if (-not $bakFiles -or $bakFiles.Count -eq 0) {
        Write-Host "No *.bak files found in $OverrideDir. Override folder is already clean." -ForegroundColor Green
    } else {
        Write-Host "Found $($bakFiles.Count) backup(s) to restore:" -ForegroundColor White
        foreach ($b in $bakFiles) {
            $activeTarget = $b.FullName.Substring(0, $b.FullName.Length - 4) # strip .bak
            $relName = $activeTarget.Substring($OverrideDir.Length).TrimStart('\', '/')
            Write-Host "Processing: $relName" -ForegroundColor Cyan
            $ok = Revert-SingleFile -TargetDiskFile $activeTarget -DisplayName $relName
            if ($ok) { $revertedCount++ }
        }
    }
} elseif (-not [string]::IsNullOrWhiteSpace($RelativePath)) {
    $cleanRelPath = $RelativePath.TrimStart('\', '/').Replace('\', '/')
    if ($cleanRelPath -like "games/client/override/*") {
        $cleanRelPath = $cleanRelPath.Substring("games/client/override/".Length)
    } elseif ($cleanRelPath -like "override/*") {
        $cleanRelPath = $cleanRelPath.Substring("override/".Length)
    }
    $targetFile = Join-Path $OverrideDir ($cleanRelPath.Replace('/', '\'))
    Write-Host "[MODE] Reverting single file: $cleanRelPath" -ForegroundColor Yellow
    $ok = Revert-SingleFile -TargetDiskFile $targetFile -DisplayName $cleanRelPath
    if ($ok) { $revertedCount++ }
} else {
    Write-Error "Please specify either -RelativePath <file> or -All to execute a revert."
    exit 1
}

# Optional Archive Restoration (strictly scoped to single verified TargetArchive)
if ($RestoreArchive) {
    $resolvedArchiveName = Split-Path $TargetArchive -Leaf
    $forbiddenArchives = @("textures.s2z", "resources94.s2z", "resources0.s2z", "resources5.s2z", "resources98.s2z")
    if ($resolvedArchiveName.ToLowerInvariant() -in $forbiddenArchives) {
        throw "[SAFETY GUARDRAIL] Refusing -RestoreArchive on protected archive '$resolvedArchiveName' (hard-linked client/server archive, client-only textures.s2z, or near 1.5GB 32-bit K2 ceiling). Only patch archives such as 'resources99.s2z' may be restored via this tool."
    }

    $targetBakPath = Join-Path $ClientGameDir "$resolvedArchiveName.bak"
    Write-Host "[ARCHIVE ROLLBACK] Checking scoped archive snapshot: $targetBakPath" -ForegroundColor Yellow
    if (-not (Test-Path -LiteralPath $targetBakPath)) {
        Write-Host "No .s2z.bak archive snapshot found for '$resolvedArchiveName' in $ClientGameDir." -ForegroundColor DarkGray
    } else {
        [void](Test-BackupSidecarManifest -BackupPath $targetBakPath -RequireSidecar)
        $origArchive = Join-Path $ClientGameDir $resolvedArchiveName
        if ($DryRun) {
            Write-Host "  [DRY-RUN] Would restore archive: $(Split-Path $targetBakPath -Leaf) -> $resolvedArchiveName" -ForegroundColor Magenta
        } else {
            Copy-Item -LiteralPath $targetBakPath -Destination $origArchive -Force
            Write-Host "  [ARCHIVE RESTORED] $resolvedArchiveName restored from verified snapshot." -ForegroundColor Green

            # Mirror to server ONLY if server already mounts this exact archive (never mirror client-only archives or overwrite NTFS hardlinks)
            $serverArchive = Join-Path $ServerGameDir $resolvedArchiveName
            if ((Test-Path -LiteralPath $ServerGameDir) -and (Test-Path -LiteralPath $serverArchive)) {
                Copy-Item -LiteralPath $origArchive -Destination $serverArchive -Force
                Write-Host "  [SERVER SYNC] Server archive mirror '$resolvedArchiveName' restored." -ForegroundColor DarkGray
            }
        }
    }
}

Write-Host "================================================================================" -ForegroundColor Cyan
Write-Host " [REVERT COMPLETE] $revertedCount file(s) restored to active override." -ForegroundColor Green
Write-Host "================================================================================" -ForegroundColor Cyan
