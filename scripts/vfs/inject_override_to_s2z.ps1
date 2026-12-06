# SPDX-License-Identifier: AGPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
# Project KONGOR V (https://github.com/guccid0nut/PKV)

<#
.SYNOPSIS
    Injects verified working files from games/client/override/ into target .s2z archives with 5-generation non-destructive backup rotation.

.DESCRIPTION
    Automates the Project Kongor Zero-Deletion Testing Protocol:
    1. Reads verified files from games/client/override/.
    2. Snapshots target .s2z archive to .s2z.bak.
    3. Atomically injects the candidate file into the target .s2z archive (strict 32-bit zip).
    4. Verifies archive integrity and entry presence.
    5. Synchronizes CRC32/size/timestamp in games/.asset_manifest/assets.db.
    6. NON-DESTRUCTIVE ROTATION: Rotates the active override file in-place through up to 5 backup generations:
       [file.ext] -> [file.ext.bak] -> [file.ext.bak_old] -> [file.ext.bak_old2] -> [file.ext.bak_old3] -> [file.ext.bak_old4]
       Renaming to .bak unmasks the .s2z archive in K2 VFS so the game tests directly from the archive,
       with 100% safety and zero file deletion.
    7. Reversible at any time with: .\scripts\vfs\revert_injected_override.ps1

.PARAMETER RelativePath
    Path relative to games/client/override/ (e.g. "ui/fe2/main_v2.interface").

.PARAMETER TargetArchive
    Name or path of target archive (e.g. "resources12.s2z", "resources99.s2z"). If omitted, auto-routes based on file path.

.PARAMETER KeepActiveInOverride
    If specified, keeps the file active in override/ as well as creating the .bak snapshot.

.PARAMETER KeepInOverride
    Alias for backwards compatibility (creates .bak as copy instead of move).

.PARAMETER DryRun
    Simulates the injection and backup rotation without modifying any files.

.EXAMPLE
    .\scripts\vfs\inject_override_to_s2z.ps1 -RelativePath "ui/fe2/main_v2.interface"
    .\scripts\vfs\revert_injected_override.ps1 -RelativePath "ui/fe2/main_v2.interface"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false, Position = 0)]
    [string]$RelativePath = "",

    [Parameter(Position = 1)]
    [string]$TargetArchive = "",

    [Parameter(Mandatory = $false)]
    [string]$BatchDirectory = "",

    [Parameter(Mandatory = $false)]
    [string[]]$RelativePaths = @(),

    [Parameter(Mandatory = $false)]
    [string]$BatchId = "",

    [Parameter(Mandatory = $false)]
    [string]$SecretScanBaseRef = "",

    [switch]$KeepActiveInOverride,
    [switch]$KeepInOverride,
    [switch]$EvictFromOverride,
    [switch]$SyncClientPackageFiles = $true,
    [switch]$DryRun,
    [switch]$SkipObligationCheck,
    [switch]$SkipTextureAudit
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$OverrideDir = Join-Path $RepoRoot "games\client\override"
$ClientPkgDir = Join-Path $RepoRoot "games\client\ClientPackageFiles"
$ClientGameDir = Join-Path $RepoRoot "games\client\game"
$ServerGameDir = Join-Path $RepoRoot "games\server\game"

# Guardrail: Prevent automated execution during git pre-push or push hooks
if ($env:KONGOR_BLOCK_INJECTION -eq "1") {
    Write-Host "[BLOCKED] Archive injection is strictly disabled during git push operations. Override files must be preserved as-is." -ForegroundColor Red
    throw "Archive injection blocked by push safety guardrail."
}

# Singleton Game-Worker Mutex Guard: block unauthorized offline workers or conflicting game-worker locks (read-only -DryRun allowed)
$workerLockScript = Join-Path $PSScriptRoot "..\kongor_worker_lock.ps1"
if (-not $DryRun -and (Test-Path -LiteralPath $workerLockScript)) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File $workerLockScript -Action assert
    if ($LASTEXITCODE -ne 0) {
        Write-Error "[WORKER-LOCK BLOCKED] Archive injection blocked by singleton game-worker mutex guard. Run: .\scripts\kongor_worker_lock.ps1 -Action status"
        exit 1
    }
}

# Step 12 Invariant: KeepActiveInOverride is TRUE by default unless -EvictFromOverride is explicitly passed
$preserveActive = (-not $EvictFromOverride.IsPresent)

Write-Host "================================================================================" -ForegroundColor Cyan
Write-Host " [KONGOR ZERO-DELETION S2Z INJECTION & 5-TIER BACKUP PROTOCOL]" -ForegroundColor Cyan
Write-Host "================================================================================" -ForegroundColor Cyan

function Normalize-RelPath {
    param([string]$RawPath)
    $clean = $RawPath.TrimStart('\', '/').Replace('\', '/')
    if ($clean -like "games/client/override/*") {
        $clean = $clean.Substring("games/client/override/".Length)
    } elseif ($clean -like "override/*") {
        $clean = $clean.Substring("override/".Length)
    }
    return $clean
}

# Build list of relative paths to process
$candidateRelPaths = New-Object System.Collections.Generic.List[string]
if (-not [string]::IsNullOrWhiteSpace($BatchDirectory)) {
    $normBatchDir = Normalize-RelPath -RawPath $BatchDirectory
    $batchDiskDir = Join-Path $OverrideDir ($normBatchDir.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $batchDiskDir)) {
        Write-Error "Batch directory does not exist in override folder: $batchDiskDir. Run 'Get-ChildItem games/client/override' to verify path."
        exit 1
    }
    $batchFiles = Get-ChildItem -LiteralPath $batchDiskDir -Recurse -File | Where-Object {
        $_.Name -notlike "*.bak*" -and $_.Name -notlike "*.active_prev" -and $_.Name -notlike ".disabled_*"
    }
    foreach ($bf in $batchFiles) {
        $rel = $bf.FullName.Substring($OverrideDir.Length).TrimStart('\', '/').Replace('\', '/')
        $candidateRelPaths.Add($rel)
    }
} elseif ($RelativePaths -and $RelativePaths.Count -gt 0) {
    foreach ($rp in $RelativePaths) {
        if (-not [string]::IsNullOrWhiteSpace($rp)) {
            $candidateRelPaths.Add((Normalize-RelPath -RawPath $rp))
        }
    }
} elseif (-not [string]::IsNullOrWhiteSpace($RelativePath)) {
    $candidateRelPaths.Add((Normalize-RelPath -RawPath $RelativePath))
} else {
    Write-Error "Must specify -RelativePath, -BatchDirectory, or -RelativePaths. Example: .\scripts\vfs\inject_override_to_s2z.ps1 -RelativePath 'ui/scripts/store2.lua'"
    exit 1
}

if ($candidateRelPaths.Count -eq 0) {
    Write-Error "No active candidate files found to inject."
    exit 1
}

$cleanRelPath = $candidateRelPaths[0]
$diskSource = Join-Path $OverrideDir ($cleanRelPath.Replace('/', '\'))

Write-Host "[INPUT] Candidate Count: $($candidateRelPaths.Count) file(s)" -ForegroundColor White
Write-Host "[INPUT] First Path     : $cleanRelPath" -ForegroundColor Gray
Write-Host "[INPUT] Keep Active    : $preserveActive (Zero-Eviction Default)" -ForegroundColor Green
Write-Host "[INPUT] Dry Run Mode   : $($DryRun.IsPresent)" -ForegroundColor Gray

# Validate all candidate files exist and pass syntax/security guards
$luaValidator = Join-Path $RepoRoot "scripts\verify_client_lua.ps1"
$xmlValidator = Join-Path $RepoRoot "scripts\verify_xml_syntax.ps1"
$textureAuditor = Join-Path $RepoRoot "scripts\assets\audit_k2_textures.ps1"
$textureExtensions = @(".dds", ".png", ".tga", ".jpg")
$textureCandidates = New-Object -TypeName 'System.Collections.Generic.List[string]'
$assetRefCandidates = New-Object -TypeName 'System.Collections.Generic.List[string]'
$textExtensions = @(".lua", ".xml", ".interface", ".package", ".mdf", ".effect", ".txt", ".json", ".cfg", ".conf")
$secretScrubHelper = Join-Path $PSScriptRoot "..\lib\Test-KongorSecretScrub.ps1"
if (Test-Path -LiteralPath $secretScrubHelper) {
    . $secretScrubHelper
}
$secretPatterns = $script:KongorSecretPatterns
$whitelistedValues = $script:KongorWhitelistedSecretValues

foreach ($relItem in $candidateRelPaths) {
    $srcItem = Join-Path $OverrideDir ($relItem.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $srcItem)) {
        $cpfFallback = Join-Path $RepoRoot ("games\client\ClientPackageFiles\" + $relItem.Replace('/', '\'))
        if ($DryRun -and (Test-Path -LiteralPath $cpfFallback)) {
            $srcItem = $cpfFallback
            if ($relItem -eq $cleanRelPath) { $diskSource = $cpfFallback }
        } else {
            Write-Error "Source file does not exist in override folder: $srcItem"
            exit 1
        }
    }

    $ext = [System.IO.Path]::GetExtension($srcItem).ToLower()
    if ($ext -in $textureExtensions) {
        $textureCandidates.Add($relItem)
    }
    if ($ext -in @(".entity", ".material", ".effect")) {
        $assetRefCandidates.Add($relItem)
    }
    if ($ext -eq ".lua" -and (Test-Path -LiteralPath $luaValidator)) {
        Write-Host "[PRE-FLIGHT] Validating Lua syntax: $relItem" -ForegroundColor Cyan
        & powershell -NoProfile -ExecutionPolicy Bypass -File $luaValidator -Path $srcItem
        if ($LASTEXITCODE -ne 0) {
            Write-Error "[PRE-FLIGHT FAILED] Lua syntax validation failed for '$srcItem'. Run: .\scripts\verify_client_lua.ps1 -Path '$srcItem'"
            exit 1
        }
    } elseif ($ext -in @(".xml", ".interface", ".package", ".mdf", ".effect", ".entity") -and (Test-Path -LiteralPath $xmlValidator)) {
        if ($candidateRelPaths.Count -eq 1) {
            Write-Host "[PRE-FLIGHT] Validating XML/UI syntax: $relItem" -ForegroundColor Cyan
            & powershell -NoProfile -ExecutionPolicy Bypass -File $xmlValidator -Path $srcItem
            if ($LASTEXITCODE -ne 0) {
                Write-Error "[PRE-FLIGHT FAILED] XML syntax validation failed for '$srcItem'. Run: .\scripts\verify_xml_syntax.ps1 -Path '$srcItem'"
                exit 1
            }
        } else {
            try {
                $doc = New-Object System.Xml.XmlDocument
                $doc.Load($srcItem)
            } catch {
                Write-Error "[PRE-FLIGHT FAILED] XML syntax validation failed for '$srcItem': $($_.Exception.Message). Run: .\scripts\verify_xml_syntax.ps1 -Path '$srcItem'"
                exit 1
            }
        }
    }

    if ($ext -in $textExtensions) {
        $scrubResult = Test-KongorSecretScrub -FilePath $srcItem
        if (-not $scrubResult.Passed) {
            $firstFinding = $scrubResult.Findings[0]
            $maskedLeak = if ($firstFinding.MaskedSnippet) { $firstFinding.MaskedSnippet } else { "****" }
            Write-Error "[SECURITY GATE FAILED] Potential hardcoded credential or secret ($($firstFinding.RuleName)) detected in '$srcItem': '$maskedLeak' (present_in_head=true). Scrub credentials or add 'kongor-security-ignore' if benign test fixture."
            exit 1
        }
    }
}

if (-not [string]::IsNullOrWhiteSpace($SecretScanBaseRef) -and (Get-Command Test-KongorSecretLeakage -ErrorAction SilentlyContinue)) {
    $leakReport = Test-KongorSecretLeakage -RepoRoot $RepoRoot -BaseRef $SecretScanBaseRef -HeadRef "HEAD"
    if (-not $leakReport.Passed) {
        $l0 = $leakReport.Leaks[0]
        Write-Error "[SECURITY GATE FAILED] Secret leak ($($l0.rule_name)) detected in commit '$($l0.commit)' file '$($l0.file_path)': '$($l0.masked_snippet)' (present_in_head=$($l0.present_in_head))."
        exit 1
    }
}

# --- K2 Texture Shadowing & Normal-Map Swizzle Pre-Flight Guard ---
if ($textureCandidates.Count -gt 0) {
    if ($SkipTextureAudit) {
        Write-Host -Object "[PRE-FLIGHT] K2 texture shadowing & normal-map swizzle audit skipped via -SkipTextureAudit." -ForegroundColor Yellow
    } else {
        if (-not (Test-Path -LiteralPath $textureAuditor)) {
            Write-Error -Message "[PRE-FLIGHT FAILED] Required K2 texture auditor missing at '$textureAuditor'. Verify checkout with 'git status -- scripts/assets/audit_k2_textures.ps1'."
            exit 1
        }
        $texFilter = if ($textureCandidates.Count -eq 1) { $textureCandidates[0] } elseif (-not [string]::IsNullOrWhiteSpace($BatchDirectory)) { (Normalize-RelPath -RawPath $BatchDirectory) } else { "" }
        Write-Host -Object "[PRE-FLIGHT] Auditing $($textureCandidates.Count) K2 texture candidate(s) for textures.s2z shadowing and RxGB swizzle hazards..." -ForegroundColor Cyan
        $texAuditFailed = $false
        $texAuditDetail = ""
        try {
            if (-not [string]::IsNullOrWhiteSpace($texFilter)) {
                & powershell -NoProfile -ExecutionPolicy Bypass -File $textureAuditor -Filter $texFilter -Strict
            } else {
                & powershell -NoProfile -ExecutionPolicy Bypass -File $textureAuditor -Strict
            }
            if ($LASTEXITCODE -ne 0) {
                $texAuditFailed = $true
                $texAuditDetail = "ExitCode=$LASTEXITCODE"
            }
        } catch {
            $texAuditFailed = $true
            $texAuditDetail = $_.Exception.Message
        }
        if ($texAuditFailed) {
            Write-Error -Message "[PRE-FLIGHT FAILED] K2 texture audit failed ($texAuditDetail). Fix UI shadowing or normal-map swizzle defects and re-verify with: .\scripts\assets\audit_k2_textures.ps1 -Strict -Detailed"
            exit 1
        }
    }
}

# --- K2 Map/Override Asset-Reference Pre-Flight Guard (Layer 4.0) ---
$mapAssetRefAuditor = Join-Path $RepoRoot "scripts\vfs\verify_map_asset_refs.ps1"
if ($assetRefCandidates.Count -gt 0 -and (Test-Path -LiteralPath $mapAssetRefAuditor)) {
    Write-Host -Object "[PRE-FLIGHT] Validating VFS asset references across $($assetRefCandidates.Count) .entity/.material/.effect candidate(s)..." -ForegroundColor Cyan
    & powershell -NoProfile -ExecutionPolicy Bypass -File $mapAssetRefAuditor -MapArchives "" -Files ($assetRefCandidates -join ',')
    if ($LASTEXITCODE -ne 0) {
        Write-Error -Message "[PRE-FLIGHT FAILED] Unresolved VFS asset reference(s) detected in candidate override files. Run: .\scripts\vfs\verify_map_asset_refs.ps1 -Files @('$($assetRefCandidates -join "','")')"
        exit 1
    }
}

# --- Reconstruction Obligation & Evidence Guard ---
$obligationValidator = Join-Path $RepoRoot "scripts\verify_evidence_obligations.ps1"
if (Test-Path -LiteralPath $obligationValidator) {
    if ($SkipObligationCheck) {
        Write-Host "[PRE-FLIGHT] Reconstruction obligation verification skipped via -SkipObligationCheck." -ForegroundColor Yellow
    } else {
        $obligationFiles = New-Object System.Collections.Generic.List[string]
        foreach ($relItem in $candidateRelPaths) {
            $obligationFiles.Add($relItem)
            $fullCandPath = Join-Path $OverrideDir ($relItem.Replace('/', '\'))
            if (Test-Path -LiteralPath $fullCandPath) {
                $obligationFiles.Add($fullCandPath)
            }
        }
        Write-Host "[PRE-FLIGHT] Checking Reconstruction Obligations across $($candidateRelPaths.Count) candidate file(s)..." -ForegroundColor Cyan
        $obligationFailed = $false
        $obligationErrDetail = ""
        try {
            & $obligationValidator -Action "audit" -Files $obligationFiles.ToArray()
            if ($LASTEXITCODE -ne 0) {
                $obligationFailed = $true
                $obligationErrDetail = "ExitCode=$LASTEXITCODE"
            }
        } catch {
            $obligationFailed = $true
            $obligationErrDetail = $_.Exception.Message
        }
        if ($obligationFailed) {
            Write-Error "[PRE-FLIGHT FAILED] Reconstruction obligation check failed ($obligationErrDetail). Run: .\scripts\verify_evidence_obligations.ps1 -Action audit -Files @('$($candidateRelPaths -join "','")') or pass -SkipObligationCheck to bypass."
            exit 1
        }
    }
}

# Safe archive routing: never route to textures.s2z, resources94.s2z (near 1.5GB limit), or hardlinked resources0/5/98.s2z
$forbiddenArchives = @("textures.s2z", "resources94.s2z", "resources0.s2z", "resources5.s2z", "resources98.s2z")
if ([string]::IsNullOrWhiteSpace($TargetArchive)) {
    $TargetArchive = "resources99.s2z"
    Write-Host "[ROUTER] Auto-routed to safe top-priority patch archive: $TargetArchive (Priority 210)" -ForegroundColor Yellow
} else {
    $TargetArchive = Split-Path $TargetArchive -Leaf
    if ($TargetArchive.ToLower() -in $forbiddenArchives) {
        Write-Error "[SAFETY GUARDRAIL] Target archive '$TargetArchive' is protected (either near the 1.5GB 32-bit K2 limit, hard-linked to server, or textures.s2z). Use -TargetArchive 'resources99.s2z'."
        exit 1
    }
    Write-Host "[ROUTER] Explicit target archive: $TargetArchive" -ForegroundColor Yellow
}

$destArchive = Join-Path $ClientGameDir $TargetArchive
if (-not (Test-Path -LiteralPath $destArchive)) {
    Write-Error "Target archive does not exist: $destArchive"
    exit 1
}

# Enforce 32-bit Zip Size Ceiling (< 1,450 MB)
$maxSafeArchiveBytes = 1450L * 1024L * 1024L
$sizeBeforeBytes = (Get-Item -LiteralPath $destArchive).Length
if ($sizeBeforeBytes -ge $maxSafeArchiveBytes) {
    Write-Error "[32-BIT ZIP GUARD] Archive '$TargetArchive' is $([math]::Round($sizeBeforeBytes / 1MB, 2)) MB, exceeding the 1,450 MB safety cap below K2's 1.5 GB signed 32-bit limit."
    exit 1
}

Write-Host "[TARGET] Archive File : $destArchive ($([math]::Round($sizeBeforeBytes / 1MB, 2)) MB)" -ForegroundColor Cyan

$auditLedgerModule = Join-Path $PSScriptRoot "..\lib\KongorAuditLedger.psm1"
if (Test-Path -LiteralPath $auditLedgerModule) {
    Import-Module $auditLedgerModule -Force -DisableNameChecking
}

function Write-BackupSidecarManifest {
    # satisfies: #110 (s2z-backup-sidecar-manifest)
    param(
        [Parameter(Mandatory = $true)][string]$BackupPath,
        [Parameter(Mandatory = $true)][string]$SourcePath
    )
    if (-not (Test-Path -LiteralPath $BackupPath)) { return }
    $hashObj = Get-FileHash -LiteralPath $BackupPath -Algorithm SHA256
    $itemInfo = Get-Item -LiteralPath $BackupPath
    $gitSnap = ""
    try {
        $gitOut = & git -C $RepoRoot status --porcelain -- $SourcePath 2>$null
        if ($gitOut) { $gitSnap = ($gitOut -join "; ").Trim() }
    } catch {}
    $metaObj = [ordered]@{
        schemaVersion     = "1.0"
        backupPath        = $BackupPath
        sourcePath        = $SourcePath
        sha256            = $hashObj.Hash.ToLowerInvariant()
        byteLength        = [long]$itemInfo.Length
        createdAt         = [DateTime]::UtcNow.ToString("o")
        blastRadius       = "high_blast_radius"
        gitStatusSnapshot = $gitSnap
    }
    $metaJson = $metaObj | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText("$BackupPath.meta.json", $metaJson + "`n", (New-Object System.Text.UTF8Encoding($false)))
}

# 5-Tier Rotation Function
function Rotate-FileBackups {
    param(
        [string]$FilePath,
        [string]$RelDisplay
    )

    $b4 = "$FilePath.bak_old4"
    $b3 = "$FilePath.bak_old3"
    $b2 = "$FilePath.bak_old2"
    $b1 = "$FilePath.bak_old"
    $b0 = "$FilePath.bak"

    # 1. Cap at 5 generations: retire oldest generation 5 if full (never delete)
    if (Test-Path -LiteralPath $b4) {
        $retireTs = Get-Date -Format 'yyyyMMdd_HHmmss'
        $retiredPath = "$b4.retired_$retireTs"
        $retireSeq = 1
        while ((Test-Path -LiteralPath $retiredPath) -or (Test-Path -LiteralPath "$retiredPath.meta.json")) {
            $retiredPath = "$b4.retired_${retireTs}_$retireSeq"
            $retireSeq++
        }
        $retiredLeaf = [System.IO.Path]::GetFileName($retiredPath)
        Rename-Item -LiteralPath $b4 -NewName $retiredLeaf -Force
        Write-Host "  [BACKUP] Retired oldest 5th backup generation: $b4 -> $retiredLeaf" -ForegroundColor DarkGray
        if (Test-Path -LiteralPath "$b4.meta.json") {
            Rename-Item -LiteralPath "$b4.meta.json" -NewName "$retiredLeaf.meta.json" -Force
        }
    }
    # 2. Shift older generations down (including .meta.json sidecar manifests)
    if (Test-Path -LiteralPath $b3) {
        Move-Item -LiteralPath $b3 -Destination $b4 -Force
        if (Test-Path -LiteralPath "$b3.meta.json") { Move-Item -LiteralPath "$b3.meta.json" -Destination "$b4.meta.json" -Force }
    }
    if (Test-Path -LiteralPath $b2) {
        Move-Item -LiteralPath $b2 -Destination $b3 -Force
        if (Test-Path -LiteralPath "$b2.meta.json") { Move-Item -LiteralPath "$b2.meta.json" -Destination "$b3.meta.json" -Force }
    }
    if (Test-Path -LiteralPath $b1) {
        Move-Item -LiteralPath $b1 -Destination $b2 -Force
        if (Test-Path -LiteralPath "$b1.meta.json") { Move-Item -LiteralPath "$b1.meta.json" -Destination "$b2.meta.json" -Force }
    }
    if (Test-Path -LiteralPath $b0) {
        Move-Item -LiteralPath $b0 -Destination $b1 -Force
        if (Test-Path -LiteralPath "$b0.meta.json") { Move-Item -LiteralPath "$b0.meta.json" -Destination "$b1.meta.json" -Force }
    }

    # 3. Rotate active file to .bak (copy by default so override/ remains active and git-clean)
    if ($preserveActive) {
        Copy-Item -LiteralPath $FilePath -Destination $b0 -Force
    } else {
        Move-Item -LiteralPath $FilePath -Destination $b0 -Force
    }
    Write-BackupSidecarManifest -BackupPath $b0 -SourcePath $FilePath
}

function Backup-Archive {
    param([string]$ArchivePath)
    $aOld = "$ArchivePath.bak_old"
    $aBak = "$ArchivePath.bak"
    if (Test-Path -LiteralPath $aBak) {
        Copy-Item -LiteralPath $aBak -Destination $aOld -Force
        if (Test-Path -LiteralPath "$aBak.meta.json") {
            Copy-Item -LiteralPath "$aBak.meta.json" -Destination "$aOld.meta.json" -Force
        }
    }
    Copy-Item -LiteralPath $ArchivePath -Destination $aBak -Force
    Write-BackupSidecarManifest -BackupPath $aBak -SourcePath $ArchivePath
    Write-Host "[ARCHIVE_SNAPSHOT] Created archive snapshot + SHA-256 sidecar manifest: $aBak" -ForegroundColor DarkCyan
}

function Log-InjectionTransaction {
    param(
        [string]$RelPath,
        [string]$Archive,
        [string]$BackupPath
    )
    $logsDir = Join-Path $RepoRoot "logs"
    if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Path $logsDir -Force | Out-Null }
    $histLog = Join-Path $logsDir "injection_history.log"
    $timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $logLine = "[$timestamp] INJECT: $RelPath -> $Archive | Backup: $BackupPath"
    try {
        Add-Content -LiteralPath $histLog -Value $logLine -Encoding utf8
    } catch {
        Write-Warning "Failed to append injection entry to '${histLog}': $($_.Exception.Message)"
    }
    if (Get-Command Write-KongorAuditRecord -ErrorAction SilentlyContinue) {
        [void](Write-KongorAuditRecord -Action "inject_override_to_s2z" -Target "$Archive/$RelPath" -Status "allowed" -Reason "Injected $RelPath into $Archive with backup $BackupPath")
    }
}

$hasNonUiCandidates = @($candidateRelPaths | Where-Object { $_ -notmatch '^(?i)ui/' }).Count -gt 0
$serverDestArchive = Join-Path $ServerGameDir $TargetArchive
$footprintPairedArchives = @(
    "resources0.s2z", "resources1.s2z", "resources2.s2z", "resources3.s2z", "resources4.s2z", "resources5.s2z",
    "resources94.s2z", "resources95.s2z", "resources96.s2z", "resources97.s2z", "resources98.s2z", "resources99.s2z"
)
$isFootprintPairedServerArchive = ($TargetArchive.ToLowerInvariant() -in $footprintPairedArchives) -and (Test-Path -LiteralPath $serverDestArchive)
$requiresServerSync = $hasNonUiCandidates -or $isFootprintPairedServerArchive

if ($DryRun) {
    Write-Host "[DRY-RUN] Would snapshot '$destArchive' -> '$destArchive.bak'" -ForegroundColor Magenta
    Write-Host "[DRY-RUN] Would inject $($candidateRelPaths.Count) file(s) (first: '$cleanRelPath') inside $TargetArchive" -ForegroundColor Magenta
    if (-not $requiresServerSync) {
        Write-Host "[DRY-RUN] Server archive sync skipped: all $($candidateRelPaths.Count) candidate file(s) are client-only UI assets (ui/*) and '$TargetArchive' is not footprint-paired." -ForegroundColor Magenta
    } elseif (Test-Path -LiteralPath $ServerGameDir) {
        Write-Host "[DRY-RUN] Would sync updated archive to '$serverDestArchive' (hasNonUi=$hasNonUiCandidates, footprintPaired=$isFootprintPairedServerArchive)." -ForegroundColor Magenta
    }
    Write-Host "[DRY-RUN] Would rotate backups: '$diskSource' -> '$diskSource.bak' (preserving up to 5 generations, KeepActive=$preserveActive)" -ForegroundColor Magenta
    Write-Host "[DRY-RUN] ZERO files would be deleted." -ForegroundColor Magenta
    exit 0
}

# Pre-flight lock check: ensure hon_x64.exe is not holding an exclusive read lock on $destArchive
try {
    $lockCheck = [System.IO.File]::Open($destArchive, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    $lockCheck.Close()
} catch {
    Write-Error "[ARCHIVE LOCKED] '$destArchive' is currently locked by a running process (likely hon_x64.exe). Stop the client first via kongor_game_client_manage action='stop', then re-run injection."
    exit 1
}

# Pre-flight server archive lock check (when non-UI candidates or verify_footprint paired archives require syncing to games/server/game/)
$serverIsHardLink = $false
if ($requiresServerSync -and (Test-Path -LiteralPath $ServerGameDir) -and (Test-Path -LiteralPath $serverDestArchive)) {
    $srcLinksPre = cmd /c "fsutil hardlink list `"$destArchive`"" 2>$null
    $dstLinksPre = cmd /c "fsutil hardlink list `"$serverDestArchive`"" 2>$null
    if ($srcLinksPre -and $dstLinksPre -and ($srcLinksPre -join ';') -eq ($dstLinksPre -join ';')) {
        $serverIsHardLink = $true
    } else {
        try {
            $srvLockCheck = [System.IO.File]::Open($serverDestArchive, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $srvLockCheck.Close()
        } catch {
            Write-Error "[SERVER ARCHIVE LOCKED] '$serverDestArchive' is currently locked by a running dedicated server worker. Stop COMPEL first via kongor_compel_manage action='stop', then re-run injection."
            exit 1
        }
    }
}

# Stage 1: Archive Snapshot & Atomic Work Copy
Backup-Archive -ArchivePath $destArchive
$tmpArchive = "$destArchive.tmp"
if (Test-Path -LiteralPath $tmpArchive) {
    Remove-Item -LiteralPath $tmpArchive -Force
}

Write-Host "[STAGE 1/5] Creating temporary archive copy for atomic update..." -ForegroundColor Yellow
Copy-Item -LiteralPath $destArchive -Destination $tmpArchive -Force

try {
    Write-Host "[STAGE 2/5] Injecting $($candidateRelPaths.Count) file(s) into $TargetArchive..." -ForegroundColor Yellow
    $zip = [System.IO.Compression.ZipFile]::Open($tmpArchive, [System.IO.Compression.ZipArchiveMode]::Update)

    # Build case-insensitive lookup dictionary for fast batch updates
    $existingMap = @{}
    foreach ($e in $zip.Entries) {
        $existingMap[$e.FullName.Replace('\', '/').ToLower()] = $e
    }

    foreach ($relItem in $candidateRelPaths) {
        $srcItem = Join-Path $OverrideDir ($relItem.Replace('/', '\'))
        $key = $relItem.ToLower()
        if ($existingMap.ContainsKey($key)) {
            $existingMap[$key].Delete()
            [void]$existingMap.Remove($key)
        }
        $entry = $zip.CreateEntry($relItem, [System.IO.Compression.CompressionLevel]::Optimal)
        $entryStream = $entry.Open()
        $fs = [System.IO.File]::OpenRead($srcItem)
        $fs.CopyTo($entryStream)
        $fs.Dispose()
        $entryStream.Dispose()
    }
    $zip.Dispose()
    Write-Host "  [OK] Injected $($candidateRelPaths.Count) file(s) successfully." -ForegroundColor Green

    # Verification read & 32-bit size cap check
    Write-Host "[STAGE 3/5] Verifying archive integrity, entry presence, and 32-bit limits..." -ForegroundColor Yellow
    $sizeAfterBytes = (Get-Item -LiteralPath $tmpArchive).Length
    if ($sizeAfterBytes -ge $maxSafeArchiveBytes) {
        throw "Post-injection archive size ($([math]::Round($sizeAfterBytes / 1MB, 2)) MB) exceeds the 1,450 MB 32-bit safety cap!"
    }

    $verifyZip = [System.IO.Compression.ZipFile]::OpenRead($tmpArchive)
    $totalEntries = $verifyZip.Entries.Count
    if ($totalEntries -gt 65535) {
        $verifyZip.Dispose()
        throw "Post-injection entry count ($totalEntries) exceeds the 65,535 16-bit central directory limit!"
    }
    $verifyMap = @{}
    foreach ($ve in $verifyZip.Entries) {
        $verifyMap[$ve.FullName.Replace('\', '/').ToLower()] = $ve.Length
    }
    foreach ($relItem in $candidateRelPaths) {
        if (-not $verifyMap.ContainsKey($relItem.ToLower())) {
            $verifyZip.Dispose()
            throw "Verification failed: '$relItem' was not found in temporary archive after write!"
        }
    }
    $verifyZip.Dispose()
    Write-Host "  [OK] Verified all $($candidateRelPaths.Count) entries. Total entries in archive: $totalEntries ($([math]::Round($sizeAfterBytes / 1MB, 2)) MB)." -ForegroundColor Green

    # Move temp over target atomically
    Move-Item -LiteralPath $tmpArchive -Destination $destArchive -Force
    Write-Host "  [OK] Atomically replaced $TargetArchive!" -ForegroundColor Green

    # Sync to server when non-UI candidates exist OR when target archive is SHA-256 paired with server (verify_footprint.ps1)
    if (Test-Path -LiteralPath $ServerGameDir) {
        if (-not $requiresServerSync) {
            Write-Host "[SYNC-SKIP] All $($candidateRelPaths.Count) candidate file(s) are client-only UI assets (ui/*) and '$TargetArchive' is not a footprint-paired server archive; skipping server archive copy." -ForegroundColor Yellow
        } elseif ($serverIsHardLink) {
            Write-Host "[SYNC] Re-linking hard-linked server mirror at $serverDestArchive after atomic archive swap..." -ForegroundColor Cyan
            Remove-Item -LiteralPath $serverDestArchive -Force
            try {
                New-Item -ItemType HardLink -Path $serverDestArchive -Target $destArchive -ErrorAction Stop | Out-Null
                Write-Host "  [OK] Re-established NTFS hard link to server archive (verify_footprint SHA-256 parity preserved)." -ForegroundColor Green
            } catch {
                Write-Host "  [WARN] Hard link re-creation fell back to full file copy ($($_.Exception.Message))." -ForegroundColor Yellow
                Copy-Item -LiteralPath $destArchive -Destination $serverDestArchive -Force
                Write-Host "  [OK] Synced updated archive to server mirror." -ForegroundColor Green
            }
        } else {
            Write-Host "[SYNC] Updating server mirror at $serverDestArchive (hasNonUi=$hasNonUiCandidates, footprintPaired=$isFootprintPairedServerArchive)..." -ForegroundColor Cyan
            Copy-Item -LiteralPath $destArchive -Destination $serverDestArchive -Force
            Write-Host "  [OK] Synced to server archive (verify_footprint SHA-256 parity preserved)." -ForegroundColor Green
        }
    }
} catch {
    if (Test-Path -LiteralPath $tmpArchive) {
        Remove-Item -LiteralPath $tmpArchive -Force -ErrorAction SilentlyContinue
    }
    Write-Error "Failed to inject into $TargetArchive : $($_.Exception.Message)"
    throw
}

# Stage 3b: Synchronize matching shadow copies in games/client/ClientPackageFiles/ (Pri 300)
$cpfSyncedCount = 0
if ($SyncClientPackageFiles) {
    foreach ($relItem in $candidateRelPaths) {
        $srcItem = Join-Path $OverrideDir ($relItem.Replace('/', '\'))
        $cpfItem = Join-Path $ClientPkgDir ($relItem.Replace('/', '\'))
        if (Test-Path -LiteralPath $cpfItem) {
            Copy-Item -LiteralPath $cpfItem -Destination "$cpfItem.bak" -Force
            Copy-Item -LiteralPath $srcItem -Destination $cpfItem -Force
            $cpfSyncedCount++
        }
    }
    if ($cpfSyncedCount -gt 0) {
        Write-Host "[CPF_PARITY] Synchronized $cpfSyncedCount matching shadow file(s) in games/client/ClientPackageFiles/ (with .bak backups)." -ForegroundColor Green
    }
}

# Stage 4: Zero-Deletion Non-Destructive Backup Rotation
Write-Host "[STAGE 4/5] Executing Zero-Deletion Backup Rotation (KeepActiveInOverride=$preserveActive)..." -ForegroundColor Yellow
foreach ($relItem in $candidateRelPaths) {
    $srcItem = Join-Path $OverrideDir ($relItem.Replace('/', '\'))
    Rotate-FileBackups -FilePath $srcItem -RelDisplay $relItem
    Log-InjectionTransaction -RelPath $relItem -Archive $TargetArchive -BackupPath "$srcItem.bak"
}
Write-Host "  [OK] Preserved active files in override/ and rotated .bak backups for $($candidateRelPaths.Count) file(s)." -ForegroundColor Green

# Stage 5: Asset Database (assets.db) Synchronization
Write-Host "[STAGE 5/5] Synchronizing with asset database (assets.db)..." -ForegroundColor Yellow
$syncScript = Join-Path $RepoRoot "tools\assetdb\sync_record.py"
if (Test-Path -LiteralPath $syncScript) {
    $effectiveBatchId = if (-not [string]::IsNullOrWhiteSpace($BatchId)) { $BatchId } else { "batch_$(Get-Date -Format 'yyyyMMdd_HHmmss')" }
    if ($candidateRelPaths.Count -eq 1 -and [string]::IsNullOrWhiteSpace($BatchId)) {
        $syncArgs = @(
            $syncScript,
            "--vpath", $cleanRelPath,
            "--file", $diskSource,
            "--archive", $TargetArchive,
            "--repo-root", $RepoRoot,
            "--action", "INJECT",
            "--backup-file", "$diskSource.bak",
            "--archive-backup", "$destArchive.bak",
            "--batch-id", $effectiveBatchId
        )
        if ($EvictFromOverride) { $syncArgs += "--evict-override" }
        & python @syncArgs
    } else {
        $tmpVpathsFile = [System.IO.Path]::GetTempFileName()
        try {
            [System.IO.File]::WriteAllLines($tmpVpathsFile, $candidateRelPaths)
            $syncArgs = @(
                $syncScript,
                "--batch-vpaths-file", $tmpVpathsFile,
                "--batch-id", $effectiveBatchId,
                "--archive", $TargetArchive,
                "--size-before", $sizeBeforeBytes,
                "--size-after", $sizeAfterBytes,
                "--cpf-synced-count", $cpfSyncedCount,
                "--archive-backup", "$destArchive.bak",
                "--repo-root", $RepoRoot,
                "--notes", "Step 12 safe non-evicting consolidation batch"
            )
            if ($EvictFromOverride) { $syncArgs += "--evict-override" }
            & python @syncArgs
        } finally {
            if (Test-Path -LiteralPath $tmpVpathsFile) {
                Remove-Item -LiteralPath $tmpVpathsFile -Force -ErrorAction SilentlyContinue
            }
        }
    }
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Asset database sync exited with code $LASTEXITCODE, but archive injection is complete."
    } else {
        Write-Host "  [OK] Asset database synchronized with CRC32, size, timestamp, shadow matrix, and batch ledger." -ForegroundColor Green
    }
}

# Stage 5b: Automatic Texture Cache Invalidation for modified textures/packages
$userdataDir = Join-Path $RepoRoot "games\client\userdata"
if (Test-Path -LiteralPath $userdataDir) {
    foreach ($relItem in $candidateRelPaths) {
        $ext = [System.IO.Path]::GetExtension($relItem).ToLower()
        if ($ext -in @(".dds", ".tga", ".png", ".package", ".interface")) {
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($relItem)
            $staleCaches = Get-ChildItem -Path $userdataDir -Filter "*$stem*" -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $_.DirectoryName -like "*texturecache*" }
            foreach ($cacheFile in $staleCaches) {
                $cacheTs = Get-Date -Format 'yyyyMMdd_HHmmss'
                Rename-Item -LiteralPath $cacheFile.FullName -NewName "$($cacheFile.Name).disabled_$cacheTs" -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Write-Host "================================================================================" -ForegroundColor Cyan
Write-Host " [SUCCESS] Safe injection & 5-tier backup rotation complete ($($candidateRelPaths.Count) file(s))" -ForegroundColor Green
Write-Host "================================================================================" -ForegroundColor Cyan
