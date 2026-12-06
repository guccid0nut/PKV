# SPDX-License-Identifier: AGPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
# Project KONGOR V (https://github.com/guccid0nut/PKV)

param(
    [string]$ArchivePath = "games/client/game/resources98.s2z",
    [string]$EntryPath = "heroes/bubbles/alt16/model_store_l.mdf",
    [int]$MaxCompressionRatio = 500,
    [int64]$MinFloorBytes = 268435456
)
Add-Type -AssemblyName System.IO.Compression.FileSystem
$z = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
try {
    $entry = $z.GetEntry($EntryPath)
    if ($entry) {
        $compressedBytes = [Math]::Max([int64]0, [int64]$entry.CompressedLength)
        $uncompressedBytes = [int64]$entry.Length
        $dynamicBudgetBytes = [Math]::Max($compressedBytes * [int64][Math]::Max(1, $MaxCompressionRatio), [Math]::Max([int64]1, $MinFloorBytes))

        if ($uncompressedBytes -lt 0 -or $uncompressedBytes -gt $dynamicBudgetBytes) {
            throw "[REA-DECOMP-BUDGET] Archive entry '$EntryPath' in '$ArchivePath' exceeds dynamic decompression budget ($uncompressedBytes bytes > $dynamicBudgetBytes bytes; compressed=$compressedBytes bytes, maxRatio=${MaxCompressionRatio}x, minFloor=$MinFloorBytes bytes). Check archive integrity with scripts/verify_xml_syntax.ps1."
        }

        $stream = $entry.Open()
        try {
            $ms = [System.IO.MemoryStream]::new()
            $buf = [byte[]]::new(8192)
            [int64]$totalRead = 0
            while ($true) {
                $read = $stream.Read($buf, 0, $buf.Length)
                if ($read -le 0) { break }
                $totalRead += $read
                if ($totalRead -gt $dynamicBudgetBytes) {
                    throw "[REA-DECOMP-BUDGET] Stream read for '$EntryPath' in '$ArchivePath' exceeded dynamic decompression budget ($totalRead bytes > $dynamicBudgetBytes bytes) mid-stream."
                }
                $ms.Write($buf, 0, $read)
            }
            $content = [System.Text.Encoding]::UTF8.GetString($ms.ToArray())
            $ms.Dispose()
        } finally {
            $stream.Dispose()
        }

        Write-Host "=== $EntryPath in $ArchivePath (compressed=$compressedBytes, uncompressed=$uncompressedBytes, budget=$dynamicBudgetBytes) ==="
        Write-Host $content
    } else {
        Write-Warning "Entry not found: $EntryPath in $ArchivePath"
    }
} finally {
    $z.Dispose()
}
