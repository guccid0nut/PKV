# SPDX-License-Identifier: AGPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
# Project KONGOR V (https://github.com/guccid0nut/PKV)

#Requires -Version 5.1
<#
.SYNOPSIS
    Verifies and synchronizes K2 Engine CVar & Console Command catalogs against retail PE binaries and live IPC.

.DESCRIPTION
    Scans UTF-16LE symbol literals in games/client/k2_x64.dll, cgame_x64.dll, and game_shared_x64.dll
    (and optionally queries a running hon_x64.exe session over \\.\pipe\kongor-native-client via -LiveProbe
    using cvarlist / cmdlist) to verify real vs. dead CVars/commands (e.g. ReloadFile/ReloadRes vs. non-existent
    ReloadEntity / res_checkModified) and synchronize docs/reference/cvar_catalog.json.

.EXAMPLE
    .\scripts\vfs\sync_k2_engine_catalogs.ps1
    .\scripts\vfs\sync_k2_engine_catalogs.ps1 -LiveProbe -UpdateCatalog
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$CvarCatalogPath = "docs/reference/cvar_catalog.json",

    [Parameter(Mandatory = $false)]
    [switch]$LiveProbe,

    [Parameter(Mandatory = $false)]
    [switch]$UpdateCatalog,

    [Parameter(Mandatory = $false)]
    [string]$PipeName = "kongor-native-client",

    [Parameter(Mandatory = $false)]
    [string]$JsonOutput = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath "..\..")).Path
$clientDir = Join-Path -Path $repoRoot -ChildPath "games\client"
$resolvedCatalogPath = if ([System.IO.Path]::IsPathRooted($CvarCatalogPath)) {
    $CvarCatalogPath
} else {
    Join-Path -Path $repoRoot -ChildPath $CvarCatalogPath
}

function Write-SyncLog {
    param(
        [string]$Message,
        [ConsoleColor]$Color = [ConsoleColor]::Cyan
    )
    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss.fff")
    Write-Host -Object "[$ts] [K2-CATALOG-SYNC] $Message" -ForegroundColor $Color
}

if (-not ("KongorUtf16PeScanner" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class KongorUtf16PeScanner {
    public static HashSet<string> ExtractAsciiUtf16Literals(string filePath, int minLen, int maxLen) {
        var result = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        byte[] data = File.ReadAllBytes(filePath);
        for (int parity = 0; parity <= 1; parity++) {
            var sb = new StringBuilder(128);
            int startIdx = parity;
            for (int i = parity; i + 1 < data.Length; i += 2) {
                byte lo = data[i];
                byte hi = data[i + 1];
                if (hi == 0 && lo >= 32 && lo <= 126) {
                    if (sb.Length == 0) startIdx = i;
                    sb.Append((char)lo);
                } else {
                    if (hi == 0 && lo == 0 && sb.Length >= minLen && sb.Length <= maxLen) {
                        string s = sb.ToString();
                        result.Add(s);
                        if (startIdx >= 1 && data[startIdx - 1] >= 32 && data[startIdx - 1] <= 126 && s.Length > minLen) {
                            result.Add(s.Substring(1));
                        }
                    }
                    sb.Clear();
                }
            }
        }
        return result;
    }
}
"@
}

function Send-NativeConsoleCommand {
    param(
        [string]$TargetPipe,
        [string]$CommandText,
        [int]$TimeoutMs = 2500,
        [uint32]$SequenceId = 1
    )
    $payload = [System.Text.Encoding]::UTF8.GetBytes($CommandText)
    $pipeStream = New-Object -TypeName System.IO.Pipes.NamedPipeClientStream -ArgumentList @(".", $TargetPipe, [System.IO.Pipes.PipeDirection]::InOut)
    try {
        $pipeStream.Connect($TimeoutMs)
        $writer = New-Object -TypeName System.IO.BinaryWriter -ArgumentList @($pipeStream)
        $writer.Write([uint16]0x574D)
        $writer.Write([uint16]0x0003)
        $writer.Write([int32]$payload.Length)
        $writer.Write([uint32]$SequenceId)
        $writer.Write($payload)
        $writer.Flush()
    } finally {
        $pipeStream.Dispose()
    }
}

$binaries = @("k2_x64.dll", "game\cgame_x64.dll", "game\game_x64.dll", "game\game_shared_x64.dll")
$binarySets = @{}
$combinedBinaryLiterals = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList @([System.StringComparer]::OrdinalIgnoreCase)

foreach ($binName in $binaries) {
    $binPath = Join-Path -Path $clientDir -ChildPath $binName
    if (-not (Test-Path -LiteralPath $binPath)) {
        throw "Required K2 binary '$binPath' not found. Verify games/client/ installation before running sync_k2_engine_catalogs.ps1."
    }
    $set = [KongorUtf16PeScanner]::ExtractAsciiUtf16Literals($binPath, 3, 80)
    $normKey = $binName -replace '\\', '/'
    $binarySets[$normKey] = $set
    foreach ($lit in $set) {
        [void]$combinedBinaryLiterals.Add($lit)
    }
    Write-SyncLog -Message "Scanned $normKey -> $($set.Count) UTF-16LE literals extracted." -Color Cyan
}

$targetSymbolProbes = @(
    "ReloadInterface",
    "ReloadInterfaces",
    "ReloadFile",
    "ReloadRes",
    "ReloadSelected",
    "ReloadModels",
    "ReloadMaterials",
    "ReloadShaders",
    "ReloadTextures",
    "ReloadEntity",
    "cvarlist",
    "cmdlist",
    "luafunctions",
    "uicmdlist",
    "uitriggerlist",
    "ListWidgets",
    "ClientSpawnUnit",
    "GameBind",
    "ui_debugScript",
    "ui_debugScriptInterface",
    "ui_debugScriptWidget",
    "ui_debugHoverWidget",
    "host_dynamicResReload",
    "host_resReloadDelay",
    "cg_drawDebugLines",
    "d_drawareaaffectors",
    "d_drawProjectileRadiuses",
    "d_drawUnitBounds",
    "cg_drawNavGrid",
    "cg_drawNavGridUnits",
    "cg_drawCursorWorldPos",
    "cg_drawEntityTypeNames",
    "res_checkModified",
    "ui_forceEnableTesting"
)

$probeReport = [ordered]@{}
foreach ($sym in $targetSymbolProbes) {
    $owners = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($binKey in $binarySets.Keys) {
        if ($binarySets[$binKey].Contains($sym)) {
            $owners.Add($binKey)
        }
    }
    $isPresent = ($owners.Count -gt 0)
    $probeReport[$sym] = [ordered]@{
        present_in_pe = $isPresent
        binaries      = $owners.ToArray()
    }
    $statusColor = if ($isPresent) { [ConsoleColor]::Green } else { [ConsoleColor]::Yellow }
    $ownerLabel = if ($isPresent) { ($owners -join ", ") } else { "ABSENT" }
    Write-SyncLog -Message ("Symbol probe {0,-26} => {1}" -f $sym, $ownerLabel) -Color $statusColor
}

$liveConsoleLines = New-Object -TypeName 'System.Collections.Generic.List[string]'
$liveVerifiedCvars = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList @([System.StringComparer]::OrdinalIgnoreCase)
$liveVerifiedCommands = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList @([System.StringComparer]::OrdinalIgnoreCase)

if ($LiveProbe) {
    $workerLockScript = Join-Path -Path $PSScriptRoot -ChildPath "..\kongor_worker_lock.ps1"
    if (Test-Path -LiteralPath $workerLockScript) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $workerLockScript -Action assert
        if ($LASTEXITCODE -ne 0) {
            throw "Worker lock assertion failed for -LiveProbe. Check lock status via: .\scripts\kongor_worker_lock.ps1 -Action status"
        }
    }

    $consoleLogCandidates = @(
        (Join-Path -Path $clientDir -ChildPath "userdata\Heroes of Newerth x64\override\console.log"),
        (Join-Path -Path $clientDir -ChildPath "userdata\Heroes of Newerth x64\console.log"),
        (Join-Path -Path $clientDir -ChildPath "console.log")
    )
    $activeConsoleLog = $null
    $bestWriteTime = [datetime]::MinValue
    foreach ($cand in $consoleLogCandidates) {
        if (Test-Path -LiteralPath $cand) {
            $fi = Get-Item -LiteralPath $cand
            if ($fi.LastWriteTimeUtc -gt $bestWriteTime) {
                $bestWriteTime = $fi.LastWriteTimeUtc
                $activeConsoleLog = $cand
            }
        }
    }
    if ($null -eq $activeConsoleLog) {
        $activeConsoleLog = $consoleLogCandidates[0]
    }

    Write-SyncLog -Message "Executing live console introspection over \\.\pipe\$PipeName (log: $activeConsoleLog)..." -Color Cyan
    Send-NativeConsoleCommand -TargetPipe $PipeName -CommandText 'Script "Cmd(''FlushLogs'')"' -SequenceId 1
    Start-Sleep -Milliseconds 120

    $startLines = if (Test-Path -LiteralPath $activeConsoleLog) {
        @(Get-Content -LiteralPath $activeConsoleLog).Count
    } else {
        0
    }

    $liveCommands = @(
        "cmdlist reload",
        "uicmdlist reload",
        "cvarlist res_",
        "cvarlist ui_debug",
        "cvarlist host_dynamic",
        "cvarlist draw",
        'Script "Cmd(''FlushLogs'')"'
    )
    [uint32]$seq = 2
    foreach ($lc in $liveCommands) {
        Send-NativeConsoleCommand -TargetPipe $PipeName -CommandText $lc -SequenceId $seq
        $seq++
        Start-Sleep -Milliseconds 120
    }
    Start-Sleep -Milliseconds 450
    Send-NativeConsoleCommand -TargetPipe $PipeName -CommandText 'Script "Cmd(''FlushLogs'')"' -SequenceId $seq
    Start-Sleep -Milliseconds 180

    if (Test-Path -LiteralPath $activeConsoleLog) {
        $allLines = @(Get-Content -LiteralPath $activeConsoleLog)
        if ($allLines.Count -gt $startLines) {
            foreach ($ln in $allLines[$startLines..($allLines.Count - 1)]) {
                $liveConsoleLines.Add([string]$ln)
                $cleanLn = ([string]$ln) -replace '^\[\d{2}:\d{2}:\d{2}\]\s*', ''
                if ($cleanLn -match '^[A-Za-z][A-Za-z0-9_]{2,}$' -and $combinedBinaryLiterals.Contains($cleanLn)) {
                    [void]$liveVerifiedCommands.Add($cleanLn)
                } elseif ($cleanLn -notmatch '\^wA\b' -and $cleanLn -match '\b([A-Za-z][A-Za-z0-9_]{2,})\s*=\s*"' -and $combinedBinaryLiterals.Contains($Matches[1])) {
                    [void]$liveVerifiedCvars.Add($Matches[1])
                }
            }
        }
    }
    Write-SyncLog -Message "Captured $($liveConsoleLines.Count) live console.log lines ($($liveVerifiedCommands.Count) reload commands, $($liveVerifiedCvars.Count) CVars)." -Color Green
}

if ($UpdateCatalog) {
    if (-not (Test-Path -LiteralPath $resolvedCatalogPath)) {
        throw "CVar catalog not found at '$resolvedCatalogPath'. Generate baseline first with: .\scripts\vfs\export_cvar_catalog.ps1"
    }
    $existingJson = Get-Content -LiteralPath $resolvedCatalogPath -Raw | ConvertFrom-Json
    $entryByName = @{}
    foreach ($ent in @($existingJson.entries)) {
        $entryByName[[string]$ent.name] = [ordered]@{
            name     = [string]$ent.name
            category = [string]$ent.category
            source   = [string]$ent.source
        }
    }

    $nativeCvarsToEnsure = @(
        @{ Name = "ui_debugScript"; Category = "ui_telemetry"; Bin = "k2_x64.dll" },
        @{ Name = "ui_debugScriptInterface"; Category = "ui_telemetry"; Bin = "k2_x64.dll" },
        @{ Name = "ui_debugScriptWidget"; Category = "ui_telemetry"; Bin = "k2_x64.dll" },
        @{ Name = "ui_debugHoverWidget"; Category = "ui_telemetry"; Bin = "k2_x64.dll" },
        @{ Name = "host_dynamicResReload"; Category = "engine_host"; Bin = "k2_x64.dll" },
        @{ Name = "host_resReloadDelay"; Category = "engine_host"; Bin = "k2_x64.dll" },
        @{ Name = "cg_drawDebugLines"; Category = "debug_overlay"; Bin = "game/game_shared_x64.dll" },
        @{ Name = "d_drawareaaffectors"; Category = "debug_overlay"; Bin = "game/game_shared_x64.dll" },
        @{ Name = "d_drawProjectileRadiuses"; Category = "debug_overlay"; Bin = "game/game_shared_x64.dll" },
        @{ Name = "vid_drawModelBounds"; Category = "debug_overlay"; Bin = "k2_x64.dll" },
        @{ Name = "cg_drawNavGrid"; Category = "debug_overlay"; Bin = "game/cgame_x64.dll" },
        @{ Name = "cg_drawNavGridUnits"; Category = "debug_overlay"; Bin = "game/cgame_x64.dll" },
        @{ Name = "cg_drawCursorWorldPos"; Category = "debug_overlay"; Bin = "game/cgame_x64.dll" },
        @{ Name = "cg_drawEntityTypeNames"; Category = "debug_overlay"; Bin = "game/cgame_x64.dll" },
        @{ Name = "releaseStage_dev"; Category = "engine_host"; Bin = "k2_x64.dll" },
        @{ Name = "releaseStage_test"; Category = "engine_host"; Bin = "k2_x64.dll" },
        @{ Name = "releaseStage_stable"; Category = "engine_host"; Bin = "k2_x64.dll" }
    )

    $addedCount = 0
    foreach ($nc in $nativeCvarsToEnsure) {
        $cName = [string]$nc.Name
        $bName = [string]$nc.Bin
        if ($binarySets[$bName].Contains($cName) -and (-not $entryByName.ContainsKey($cName))) {
            $entryByName[$cName] = [ordered]@{
                name     = $cName
                category = [string]$nc.Category
                source   = "games/client/$bName"
            }
            $addedCount++
        }
    }

    $sortedNames = @($entryByName.Keys | Sort-Object)
    $sortedEntries = New-Object -TypeName 'System.Collections.Generic.List[object]'
    foreach ($k in $sortedNames) {
        $sortedEntries.Add($entryByName[$k])
    }

    $updatedPayload = [ordered]@{
        schema_version = "1.0.0"
        generated_at   = (Get-Date).ToString("o")
        total_cvars    = $sortedNames.Count
        cvar_names     = $sortedNames
        entries        = $sortedEntries.ToArray()
    }
    $utf8NoBom = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList @($false)
    [System.IO.File]::WriteAllText($resolvedCatalogPath, ($updatedPayload | ConvertTo-Json -Depth 5) + "`n", $utf8NoBom)
    Write-SyncLog -Message "Updated '$resolvedCatalogPath' -> $($sortedNames.Count) total CVars ($addedCount verified native telemetry CVars added)." -Color Green
}

if (-not [string]::IsNullOrWhiteSpace($JsonOutput)) {
    $reportObj = [ordered]@{
        generatedAt        = (Get-Date).ToString("o")
        liveProbeExecuted  = [bool]$LiveProbe
        symbolProbes       = $probeReport
        liveCommandsFound  = @($liveVerifiedCommands | Sort-Object)
        liveCvarsFound     = @($liveVerifiedCvars | Sort-Object)
        liveConsoleExcerpt = @($liveConsoleLines | Select-Object -First 80)
    }
    $utf8NoBomOut = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList @($false)
    [System.IO.File]::WriteAllText($JsonOutput, ($reportObj | ConvertTo-Json -Depth 6) + "`n", $utf8NoBomOut)
    Write-SyncLog -Message "Wrote JSON probe report to '$JsonOutput'." -Color Green
}
