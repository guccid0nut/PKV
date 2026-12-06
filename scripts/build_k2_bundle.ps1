# SPDX-License-Identifier: AGPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
# Project KONGOR V (https://github.com/guccid0nut/PKV)

#Requires -Version 5.1
<#
.SYNOPSIS
    Deterministic Single-Source K2 .s2z Bundle Assembler (< 1.2 GiB strict 32-bit shards).
.DESCRIPTION
    Assembles K2 engine .s2z archive shards directly from a single canonical authoring tree
    (default: games/client/override) with bit-for-bit deterministic output:
      - Lexically sorted forward-slash VFS entry paths
      - Fixed UTC/DOS entry timestamps (2026-01-01T00:00:00Z) for reproducible SHA-256 digests
      - Strict 32-bit ZIP format (zero ZIP64 EOCD/locator signatures, <= 55,000 entries per shard)
      - Hard shard size cap (default: 1,200 MiB / < 1.2 GiB, preventing K2 32-bit archive overflow)
      - Fast STORED compression for pre-compressed media (.dds/.png/.ogg/.mp3) and DEFLATED for text/Lua/XML
      - Emits bundle_manifest.json with shard SHA-256 hashes, entry counts, and byte totals
.EXAMPLE
    .\scripts\build_k2_bundle.ps1 -OutputDir artifacts/k2-bundle -DryRun
    .\scripts\build_k2_bundle.ps1 -SourceDir games/client/override -OutputDir artifacts/k2-bundle
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$SourceDir = "",

    [Parameter(Mandatory = $false)]
    [string]$OutputDir = "",

    [Parameter(Mandatory = $false)]
    [string]$ShardPrefix = "resources",

    [Parameter(Mandatory = $false)]
    [ValidateRange(0, 99)]
    [int]$StartShardIndex = 90,

    [Parameter(Mandatory = $false)]
    [ValidateRange(65536, 1288490188)]
    [long]$MaxShardBytes = 1258291200, # 1,200 MiB (< 1.2 GiB hard cap for K2 32-bit VFS safety)

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 60000)]
    [int]$MaxEntriesPerShard = 55000,

    [Parameter(Mandatory = $false)]
    [switch]$SkipValidation,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [string]$JsonOutput = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path

if ([string]::IsNullOrWhiteSpace($SourceDir)) {
    $SourceDir = Join-Path $repoRoot "games\client\override"
} elseif (-not [System.IO.Path]::IsPathRooted($SourceDir)) {
    $SourceDir = Join-Path $repoRoot $SourceDir
}

if (-not (Test-Path -LiteralPath $SourceDir -PathType Container)) {
    throw "[K2-BUNDLE] Source directory not found: '$SourceDir'. Pass -SourceDir pointing to a canonical K2 authoring tree."
}
$resolvedSource = (Resolve-Path -LiteralPath $SourceDir).Path

if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $repoRoot "artifacts\k2-bundle"
} elseif (-not [System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $repoRoot $OutputDir
}

$fullSourceNorm = [System.IO.Path]::GetFullPath($resolvedSource).TrimEnd('\', '/')
$fullOutputNorm = [System.IO.Path]::GetFullPath($OutputDir).TrimEnd('\', '/')
if ($fullOutputNorm.Equals($fullSourceNorm, [System.StringComparison]::OrdinalIgnoreCase) -or
    $fullOutputNorm.StartsWith($fullSourceNorm + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "[K2-BUNDLE] OutputDir '$fullOutputNorm' cannot be equal to or inside SourceDir '$fullSourceNorm' (prevents recursive .s2z bundling). Pass an external -OutputDir."
}

$storedExtensions = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($ext in @(".dds", ".png", ".jpg", ".jpeg", ".ogg", ".mp3", ".zip", ".bin", ".lut", ".ttf", ".otf")) {
    [void]$storedExtensions.Add($ext)
}

$excludedExtensions = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($ext in @(".s2z", ".bak", ".tmp", ".log", ".dmp", ".mdmp", ".pdb", ".ilk", ".exp", ".lib", ".cs", ".cpp", ".py", ".ps1")) {
    [void]$excludedExtensions.Add($ext)
}

$xmlValidationExtensions = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($ext in @(".xml", ".interface", ".package", ".entity", ".material", ".mdf", ".effect")) {
    [void]$xmlValidationExtensions.Add($ext)
}

function Test-ExcludedRelativePath {
    param([string]$RelPath)
    $norm = ($RelPath -replace '\\', '/').TrimStart('/')
    if ($norm -match '(?i)^logs/' -or $norm -match '(?i)/logs/') { return $true }
    if ($norm -match '(?i)\.bak($|[_0-9])' -or $norm -match '(?i)\.active_prev$' -or $norm -match '(?i)\.disabled_') { return $true }
    if ($norm -match '(?i)(^|/)_probes/' -or $norm -match '(?i)^kongor_vfs_probe\.cfg$') { return $true }
    $ext = [System.IO.Path]::GetExtension($norm)
    if (-not [string]::IsNullOrEmpty($ext) -and $excludedExtensions.Contains($ext)) { return $true }
    return $false
}

function Get-ZipEntryBudgetBytes {
    param(
        [string]$RelPath,
        [long]$Length,
        [bool]$IsStored
    )
    $nameByteCount = [long][System.Text.Encoding]::UTF8.GetByteCount($RelPath)
    $deflateMargin = if ($IsStored) {
        0L
    } else {
        [long]([Math]::Ceiling([double]$Length / 16384.0) * 5.0) + 16L
    }
    return ($Length + 96L + (2L * $nameByteCount) + $deflateMargin)
}

function Invoke-Luac51Check {
    param(
        [string]$LuacBin,
        [string]$FilePath
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $LuacBin
    $escapedPath = $FilePath.Replace('"', '\"')
    $psi.Arguments = "-p `"$escapedPath`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()
    $stdoutText = $stdoutTask.Result
    $stderrText = $stderrTask.Result
    $exitCode = $proc.ExitCode
    $proc.Dispose()

    return [PSCustomObject]@{
        ExitCode = $exitCode
        StdOut   = $stdoutText
        StdErr   = $stderrText
    }
}

function Get-ShardFileName {
    param([string]$Prefix, [int]$OffsetIndex)
    $slot = $StartShardIndex + $OffsetIndex
    if ($slot -le 99) {
        return ("{0}{1:D2}.s2z" -f $Prefix, $slot)
    }
    # K2 CFileManager::RegisterArchives 2-char suffix fallback: a0..z9
    $alphaOffset = $slot - 100
    $letterIdx = [int][Math]::Floor($alphaOffset / 10)
    $digit = $alphaOffset % 10
    if ($letterIdx -ge 26) {
        throw "[K2-BUNDLE] Exhausted 2-character K2 .s2z shard suffix space (slot=$slot)."
    }
    $letter = [char]([int][char]'a' + $letterIdx)
    return ("{0}{1}{2}.s2z" -f $Prefix, $letter, $digit)
}

function Test-NoZip64Signatures {
    param([string]$ArchivePath)
    $fs = [System.IO.File]::OpenRead($ArchivePath)
    try {
        $fileLen = $fs.Length
        if ($fileLen -lt 22) {
            Write-Warning "[K2-BUNDLE][32BIT] Archive '$ArchivePath' too small ($fileLen bytes < 22-byte EOCD)."
            return $false
        }

        # Scan backward from EOF for real EOCD (PK\x05\x06) verifying commentLen == remainingBytes
        $maxSearch = [int][Math]::Min([long]65557, $fileLen)
        $searchStart = $fileLen - $maxSearch
        $fs.Position = $searchStart
        $tailBuf = New-Object byte[] $maxSearch
        $bytesRead = 0
        while ($bytesRead -lt $maxSearch) {
            $chunk = $fs.Read($tailBuf, $bytesRead, $maxSearch - $bytesRead)
            if ($chunk -le 0) { break }
            $bytesRead += $chunk
        }

        $eocdPosInBuf = -1
        for ($i = $bytesRead - 22; $i -ge 0; $i--) {
            if ($tailBuf[$i] -eq 0x50 -and $tailBuf[$i + 1] -eq 0x4B -and
                $tailBuf[$i + 2] -eq 0x05 -and $tailBuf[$i + 3] -eq 0x06) {
                $commentLen = [int][System.BitConverter]::ToUInt16($tailBuf, $i + 20)
                $remaining = ($bytesRead - $i) - 22
                if ($commentLen -eq $remaining) {
                    $eocdPosInBuf = $i
                    break
                }
            }
        }

        if ($eocdPosInBuf -lt 0) {
            Write-Warning "[K2-BUNDLE][32BIT] Could not locate valid EOCD (PK\x05\x06) in '$ArchivePath'."
            return $false
        }

        $eocdOffset = $searchStart + [long]$eocdPosInBuf
        $diskNum = [System.BitConverter]::ToUInt16($tailBuf, $eocdPosInBuf + 4)
        $cdStartDisk = [System.BitConverter]::ToUInt16($tailBuf, $eocdPosInBuf + 6)
        $entriesOnDisk = [System.BitConverter]::ToUInt16($tailBuf, $eocdPosInBuf + 8)
        $totalEntries = [System.BitConverter]::ToUInt16($tailBuf, $eocdPosInBuf + 10)
        $cdSize = [System.BitConverter]::ToUInt32($tailBuf, $eocdPosInBuf + 12)
        $cdOffset = [System.BitConverter]::ToUInt32($tailBuf, $eocdPosInBuf + 16)

        $u16Sentinel = [uint16]::MaxValue
        $u32Sentinel = [uint32]::MaxValue
        if ($diskNum -ge $u16Sentinel -or $cdStartDisk -ge $u16Sentinel -or
            $entriesOnDisk -ge $u16Sentinel -or $totalEntries -ge $u16Sentinel -or
            $cdSize -ge $u32Sentinel -or $cdOffset -ge $u32Sentinel) {
            Write-Warning ("[K2-BUNDLE][32BIT] ZIP64 sentinel in EOCD of '{0}': disk={1} cdDisk={2} entries={3}/{4} cdSize={5} cdOffset={6}" -f `
                $ArchivePath, $diskNum, $cdStartDisk, $entriesOnDisk, $totalEntries, $cdSize, $cdOffset)
            return $false
        }

        if (([long]$cdOffset + [long]$cdSize) -gt $eocdOffset) {
            Write-Warning ("[K2-BUNDLE][32BIT] Invalid Central Directory bounds in '{0}': cdOffset={1} cdSize={2} eocdOffset={3}" -f `
                $ArchivePath, $cdOffset, $cdSize, $eocdOffset)
            return $false
        }

        # Check exact 20 bytes immediately preceding EOCD for ZIP64 EOCD Locator (PK\x06\x07)
        if ($eocdOffset -ge 20) {
            $locBuf = New-Object byte[] 4
            $fs.Position = $eocdOffset - 20
            if ($fs.Read($locBuf, 0, 4) -eq 4 -and
                $locBuf[0] -eq 0x50 -and $locBuf[1] -eq 0x4B -and
                $locBuf[2] -eq 0x06 -and $locBuf[3] -eq 0x07) {
                Write-Warning "[K2-BUNDLE][32BIT] Forbidden ZIP64 EOCD Locator (PK\x06\x07) immediately preceding EOCD at offset $($eocdOffset - 20) in '$ArchivePath'."
                return $false
            }
        }

        # Walk every Central Directory entry (PK\x01\x02) verifying zero ZIP64 extra fields (0x0001) or sentinels
        $cdLenInt = [int]$cdSize
        $cdBuf = New-Object byte[] $cdLenInt
        $fs.Position = [long]$cdOffset
        $cdRead = 0
        while ($cdRead -lt $cdLenInt) {
            $chunk = $fs.Read($cdBuf, $cdRead, $cdLenInt - $cdRead)
            if ($chunk -le 0) { break }
            $cdRead += $chunk
        }
        if ($cdRead -ne $cdLenInt) {
            Write-Warning "[K2-BUNDLE][32BIT] Truncated Central Directory in '$ArchivePath' (read $cdRead of $cdLenInt bytes)."
            return $false
        }

        $pos = 0
        $parsedEntries = 0
        while ($pos -lt $cdLenInt) {
            if (($pos + 46) -gt $cdLenInt) {
                Write-Warning "[K2-BUNDLE][32BIT] Truncated Central Directory entry header at offset $pos in '$ArchivePath'."
                return $false
            }
            if ($cdBuf[$pos] -ne 0x50 -or $cdBuf[$pos + 1] -ne 0x4B -or
                $cdBuf[$pos + 2] -ne 0x01 -or $cdBuf[$pos + 3] -ne 0x02) {
                Write-Warning "[K2-BUNDLE][32BIT] Invalid Central Directory entry signature at offset $pos in '$ArchivePath'."
                return $false
            }

            $compSize = [System.BitConverter]::ToUInt32($cdBuf, $pos + 20)
            $uncompSize = [System.BitConverter]::ToUInt32($cdBuf, $pos + 24)
            $fileNameLen = [int][System.BitConverter]::ToUInt16($cdBuf, $pos + 28)
            $extraLen = [int][System.BitConverter]::ToUInt16($cdBuf, $pos + 30)
            $entryCommentLen = [int][System.BitConverter]::ToUInt16($cdBuf, $pos + 32)
            $entryDiskStart = [System.BitConverter]::ToUInt16($cdBuf, $pos + 34)
            $localHdrOffset = [System.BitConverter]::ToUInt32($cdBuf, $pos + 42)

            if ($compSize -ge $u32Sentinel -or $uncompSize -ge $u32Sentinel -or
                $localHdrOffset -ge $u32Sentinel -or $entryDiskStart -ge $u16Sentinel) {
                $safeNameLen = [Math]::Min($fileNameLen, [Math]::Max(0, $cdLenInt - ($pos + 46)))
                $entryName = [System.Text.Encoding]::UTF8.GetString($cdBuf, $pos + 46, $safeNameLen)
                Write-Warning ("[K2-BUNDLE][32BIT] ZIP64 sentinel in CD entry '{0}': comp={1} uncomp={2} offset={3} disk={4}" -f `
                    $entryName, $compSize, $uncompSize, $localHdrOffset, $entryDiskStart)
                return $false
            }

            $extraStart = $pos + 46 + $fileNameLen
            $extraEnd = $extraStart + $extraLen
            $nextPos = $extraEnd + $entryCommentLen
            if ($nextPos -gt $cdLenInt) {
                Write-Warning "[K2-BUNDLE][32BIT] Central Directory entry overflows CD bounds at offset $pos in '$ArchivePath'."
                return $false
            }

            $exPos = $extraStart
            while (($exPos + 4) -le $extraEnd) {
                $headerId = [System.BitConverter]::ToUInt16($cdBuf, $exPos)
                $dataSize = [int][System.BitConverter]::ToUInt16($cdBuf, $exPos + 2)
                if ($headerId -eq 0x0001) {
                    $entryName = [System.Text.Encoding]::UTF8.GetString($cdBuf, $pos + 46, $fileNameLen)
                    Write-Warning "[K2-BUNDLE][32BIT] Forbidden ZIP64 Extended Information Extra Field (0x0001) in CD entry '$entryName' of '$ArchivePath'."
                    return $false
                }
                if (($exPos + 4 + $dataSize) -gt $extraEnd) {
                    Write-Warning "[K2-BUNDLE][32BIT] Malformed extra field bounds at offset $exPos in '$ArchivePath'."
                    return $false
                }
                $exPos += 4 + $dataSize
            }

            $parsedEntries++
            $pos = $nextPos
        }

        if ($parsedEntries -ne [int]$totalEntries) {
            Write-Warning "[K2-BUNDLE][32BIT] CD entry count mismatch in '$ArchivePath': parsed=$parsedEntries expected=$totalEntries."
            return $false
        }

        return $true
    } finally {
        $fs.Dispose()
    }
}

Write-Host "================================================================================" -ForegroundColor Cyan
Write-Host " [KONGOR SINGLE-SOURCE K2 BUNDLE ASSEMBLER] Strict 32-Bit Deterministic Shards" -ForegroundColor Cyan
Write-Host " SourceDir     : $resolvedSource" -ForegroundColor Gray
Write-Host " OutputDir     : $OutputDir" -ForegroundColor Gray
Write-Host " MaxShardBytes : $MaxShardBytes ($([math]::Round($MaxShardBytes / 1MB, 1)) MiB)" -ForegroundColor Gray
Write-Host " DryRun        : $($DryRun.IsPresent)" -ForegroundColor Gray
Write-Host "================================================================================" -ForegroundColor Cyan

# 1. Discover and lexically sort all eligible source files
$allDiskFiles = @(Get-ChildItem -LiteralPath $resolvedSource -Recurse -File)
$eligibleItems = New-Object 'System.Collections.Generic.List[object]'
$excludedCount = 0
$excludedNestedS2zCount = 0

foreach ($f in $allDiskFiles) {
    $rel = $f.FullName.Substring($resolvedSource.Length).TrimStart('\', '/') -replace '\\', '/'
    $extLower = $f.Extension.ToLowerInvariant()
    if ($extLower -eq ".s2z") {
        Write-Warning "[K2-BUNDLE][SCAN] Excluding nested archive '$rel' (.s2z archives inside SourceDir are never recursively bundled)."
        $excludedCount++
        $excludedNestedS2zCount++
        continue
    }
    if (Test-ExcludedRelativePath -RelPath $rel) {
        $excludedCount++
        continue
    }
    $isStored = $storedExtensions.Contains($extLower)
    $itemBudget = Get-ZipEntryBudgetBytes -RelPath $rel -Length ([long]$f.Length) -IsStored $isStored
    if (($itemBudget + 22L) -gt $MaxShardBytes) {
        throw "[K2-BUNDLE] Single asset '$rel' (raw=$($f.Length) bytes, budgetedWithHeadersAndEocd=$($itemBudget + 22L) bytes) exceeds MaxShardBytes ($MaxShardBytes). Increase -MaxShardBytes or exclude streaming video."
    }
    $eligibleItems.Add([PSCustomObject]@{
        RelPath = $rel
        FullPath = $f.FullName
        Length = [long]$f.Length
        Extension = $extLower
        IsStored = $isStored
        ItemBudget = $itemBudget
    })
}

$sortedItems = @($eligibleItems | Sort-Object -Property @{ Expression = { $_.RelPath.ToLowerInvariant() } }, @{ Expression = { $_.RelPath } })
Write-Host "[SCAN] Eligible=$($sortedItems.Count) file(s) | Excluded=$excludedCount (nestedS2z=$excludedNestedS2zCount)" -ForegroundColor White

# 2. Optional syntax pre-flight validation (Lua bytecode + XML syntax)
$validatedLua = 0
$validatedXml = 0
$relaxedXmlWarnings = New-Object 'System.Collections.Generic.List[object]'
$resolvedLuacBin = ""
if (-not $SkipValidation -and $sortedItems.Count -gt 0) {
    $luacCandidates = @(
        (Join-Path $repoRoot "native\build\luac51_build\Release\luac51.exe"),
        (Join-Path $repoRoot "native\tools\luac51\build\Release\luac51.exe"),
        (Join-Path $repoRoot "artifacts\native-binaries\windows-x64\luac51.exe"),
        (Join-Path $repoRoot ".tools\bin\lua\luac51.exe"),
        (Join-Path $repoRoot "tools\luac51.exe"),
        (Join-Path $repoRoot ".tools\bin\luac51.exe")
    )
    $luacBin = $luacCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if ([string]::IsNullOrWhiteSpace($luacBin)) {
        $luacCmd = Get-Command luac51 -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $luacCmd -and -not [string]::IsNullOrWhiteSpace($luacCmd.Source)) {
            $luacBin = $luacCmd.Source
        }
    }

    $luaItemCount = @($sortedItems | Where-Object { $_.Extension -eq ".lua" }).Count
    if ($luaItemCount -gt 0 -and [string]::IsNullOrWhiteSpace($luacBin)) {
        throw "[K2-BUNDLE] Found $luaItemCount .lua file(s) to bundle, but luac51.exe was not found in repo paths ($($luacCandidates -join ', ')) or PATH. Build native luac51 or pass -SkipValidation explicitly."
    }
    if (-not [string]::IsNullOrWhiteSpace($luacBin)) {
        $resolvedLuacBin = $luacBin
    }

    foreach ($item in $sortedItems) {
        if ($item.Extension -eq ".lua") {
            $luacRes = Invoke-Luac51Check -LuacBin $luacBin -FilePath $item.FullPath
            if ($luacRes.ExitCode -ne 0) {
                $errDetail = if (-not [string]::IsNullOrWhiteSpace($luacRes.StdErr)) {
                    $luacRes.StdErr.Trim()
                } elseif (-not [string]::IsNullOrWhiteSpace($luacRes.StdOut)) {
                    $luacRes.StdOut.Trim()
                } else {
                    "(no stderr captured)"
                }
                throw "[K2-BUNDLE] Lua 5.1 syntax check failed for '$($item.RelPath)' (luac51 exit $($luacRes.ExitCode)): $errDetail. Fix syntax before bundling."
            }
            $validatedLua++
        } elseif ($xmlValidationExtensions.Contains($item.Extension)) {
            try {
                $xdoc = New-Object System.Xml.XmlDocument
                $xdoc.Load($item.FullPath)
                $validatedXml++
            } catch {
                # K2 XML files occasionally use relaxed/fragment entities; only fail hard on strict .xml/.interface/.package
                if ($item.Extension -in @(".xml", ".interface", ".package")) {
                    throw "[K2-BUNDLE] XML syntax error in '$($item.RelPath)': $($_.Exception.Message)"
                }
                $warnMsg = $_.Exception.Message
                $relaxedXmlWarnings.Add([ordered]@{
                    relPath = $item.RelPath
                    extension = $item.Extension
                    message = $warnMsg
                })
                Write-Warning "[K2-BUNDLE][VALIDATE][RELAXED-XML] '$($item.RelPath)': $warnMsg"
            }
        }
    }
    Write-Host "[VALIDATE] Lua=$validatedLua | XML=$validatedXml | RelaxedXmlWarnings=$($relaxedXmlWarnings.Count) checked with 0 hard errors (luac51='$resolvedLuacBin')." -ForegroundColor Green
}

# 3. Deterministic greedy shard partitioning (< MaxShardBytes and <= MaxEntriesPerShard)
$shards = New-Object 'System.Collections.Generic.List[object]'
$currentEntries = New-Object 'System.Collections.Generic.List[object]'
$currentEstimatedBytes = 22L # EOCD record size

foreach ($item in $sortedItems) {
    $itemBudget = $item.ItemBudget
    if ($currentEntries.Count -gt 0 -and
        (($currentEstimatedBytes + $itemBudget) -gt $MaxShardBytes -or
         ($currentEntries.Count + 1) -gt $MaxEntriesPerShard)) {
        $shards.Add([PSCustomObject]@{
            Index = $shards.Count
            FileName = (Get-ShardFileName -Prefix $ShardPrefix -OffsetIndex $shards.Count)
            Entries = $currentEntries.ToArray()
            EstimatedBytes = $currentEstimatedBytes
        })
        $currentEntries = New-Object 'System.Collections.Generic.List[object]'
        $currentEstimatedBytes = 22L
    }
    $currentEntries.Add($item)
    $currentEstimatedBytes += $itemBudget
}

if ($currentEntries.Count -gt 0) {
    $shards.Add([PSCustomObject]@{
        Index = $shards.Count
        FileName = (Get-ShardFileName -Prefix $ShardPrefix -OffsetIndex $shards.Count)
        Entries = $currentEntries.ToArray()
        EstimatedBytes = $currentEstimatedBytes
    })
}

# 4. Pack deterministic 32-bit .s2z shards (or report dry-run plan)
$fixedTimestamp = New-Object System.DateTimeOffset(2026, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
$shardManifests = New-Object 'System.Collections.Generic.List[object]'
$totalPackedBytes = 0L

if (-not $DryRun) {
    if (-not (Test-Path -LiteralPath $OutputDir -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $OutputDir -Force)
    }
}

foreach ($shard in $shards) {
    $outPath = Join-Path $OutputDir $shard.FileName
    if ($DryRun) {
        Write-Host ("  [DRY-RUN] {0}: {1} entries (~{2} bytes)" -f $shard.FileName, $shard.Entries.Count, $shard.EstimatedBytes) -ForegroundColor Yellow
        $shardManifests.Add([ordered]@{
            fileName = $shard.FileName
            entryCount = $shard.Entries.Count
            estimatedBytes = $shard.EstimatedBytes
            actualBytes = 0
            sha256 = ""
            strict32BitVerified = $false
        })
        continue
    }

    $tmpPath = "$outPath.tmp"
    if (Test-Path -LiteralPath $tmpPath) { Remove-Item -LiteralPath $tmpPath -Force }

    $outStream = [System.IO.File]::Create($tmpPath)
    try {
        $zip = New-Object System.IO.Compression.ZipArchive($outStream, [System.IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            foreach ($entryItem in $shard.Entries) {
                $compLevel = if ($entryItem.IsStored) {
                    [System.IO.Compression.CompressionLevel]::NoCompression
                } else {
                    [System.IO.Compression.CompressionLevel]::Optimal
                }
                $zipEntry = $zip.CreateEntry($entryItem.RelPath, $compLevel)
                $zipEntry.LastWriteTime = $fixedTimestamp
                $entryStream = $zipEntry.Open()
                try {
                    $srcStream = [System.IO.File]::OpenRead($entryItem.FullPath)
                    try {
                        $srcStream.CopyTo($entryStream)
                    } finally {
                        $srcStream.Dispose()
                    }
                } finally {
                    $entryStream.Dispose()
                }
            }
        } finally {
            $zip.Dispose()
        }
    } finally {
        $outStream.Dispose()
    }

    $fi = Get-Item -LiteralPath $tmpPath
    if ($fi.Length -gt $MaxShardBytes) {
        Remove-Item -LiteralPath $tmpPath -Force
        throw "[K2-BUNDLE] Assembled shard '$($shard.FileName)' ($($fi.Length) bytes) exceeded MaxShardBytes ($MaxShardBytes)."
    }
    $is32Bit = Test-NoZip64Signatures -ArchivePath $tmpPath
    if (-not $is32Bit) {
        Remove-Item -LiteralPath $tmpPath -Force
        throw "[K2-BUNDLE] Assembled shard '$($shard.FileName)' contains forbidden ZIP64 signatures (K2 32-bit VFS incompatible)."
    }

    Move-Item -LiteralPath $tmpPath -Destination $outPath -Force
    $sha256 = (Get-FileHash -LiteralPath $outPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $totalPackedBytes += $fi.Length

    Write-Host ("  [SHARD] {0}: {1} entries | {2} bytes ({3} MiB) | sha256={4} | 32bit=OK" -f `
        $shard.FileName, $shard.Entries.Count, $fi.Length, [math]::Round($fi.Length / 1MB, 2), $sha256.Substring(0, 16)) -ForegroundColor Green

    $shardManifests.Add([ordered]@{
        fileName = $shard.FileName
        entryCount = $shard.Entries.Count
        estimatedBytes = $shard.EstimatedBytes
        actualBytes = $fi.Length
        sha256 = $sha256
        strict32BitVerified = $is32Bit
    })
}

$sw.Stop()
$manifest = [ordered]@{
    schemaVersion = 1
    sourceDir = $resolvedSource
    outputDir = $OutputDir
    dryRun = $DryRun.IsPresent
    maxShardBytes = $MaxShardBytes
    maxEntriesPerShard = $MaxEntriesPerShard
    totalFiles = $sortedItems.Count
    excludedFiles = $excludedCount
    excludedNestedS2zFiles = $excludedNestedS2zCount
    validatedLua = $validatedLua
    validatedXml = $validatedXml
    luac51Path = $resolvedLuacBin
    relaxedXmlWarningCount = $relaxedXmlWarnings.Count
    relaxedXmlWarnings = @($relaxedXmlWarnings.ToArray())
    shardCount = $shardManifests.Count
    totalPackedBytes = $totalPackedBytes
    elapsedMs = $sw.ElapsedMilliseconds
    shards = @($shardManifests.ToArray())
}

$manifestJson = $manifest | ConvertTo-Json -Depth 6
if (-not $DryRun) {
    $manifestPath = Join-Path $OutputDir "bundle_manifest.json"
    [System.IO.File]::WriteAllText($manifestPath, $manifestJson, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "[MANIFEST] Wrote $manifestPath" -ForegroundColor Cyan
}
if (-not [string]::IsNullOrWhiteSpace($JsonOutput)) {
    $jsonParent = Split-Path -Parent $JsonOutput
    if (-not [string]::IsNullOrWhiteSpace($jsonParent) -and -not (Test-Path -LiteralPath $jsonParent)) {
        [void](New-Item -ItemType Directory -Path $jsonParent -Force)
    }
    [System.IO.File]::WriteAllText($JsonOutput, $manifestJson, (New-Object System.Text.UTF8Encoding($false)))
}

Write-Host "================================================================================" -ForegroundColor Cyan
Write-Host (" [K2-BUNDLE SUCCESS] {0} file(s) -> {1} strict 32-bit shard(s) ({2} MiB) in {3}ms" -f `
    $sortedItems.Count, $shardManifests.Count, [math]::Round($totalPackedBytes / 1MB, 2), $sw.ElapsedMilliseconds) -ForegroundColor Green
Write-Host "================================================================================" -ForegroundColor Cyan
