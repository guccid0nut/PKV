# SPDX-License-Identifier: AGPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
# Project KONGOR V (https://github.com/guccid0nut/PKV)

#Requires -Version 5.1
<#
.SYNOPSIS
    Bring-Your-Own-Assets (BYOA) local hydration helper for Project KONGOR V cleanroom clones.

.DESCRIPTION
    Cleanroom GitHub clones of Project KONGOR V ship zero retail Heroes of Newerth executables,
    .s2z archives, textures, icons, models, audio, or character lore prose. All services, desktop
    launchers, native shims, and unit tests compile and run out of the box using cleanroom
    geometric placeholders and factual numeric schemas.

    If you have your own lawfully obtained Heroes of Newerth (v4.10.1) installation on disk,
    run this script locally to:
      1. Register GameClientPath (and optional GameServerPath) in local .NET User Secrets so
         WILLOWMAKER, COMPEL, NEXUS Control Panel, and TAO MCP auto-discover your game files.
      2. Hydrate localized string tables (entities_en.str) from your own local resources0.s2z
         into local web-ui metadata JSONs on your workstation.
      3. Hydrate all 36 arena & custom map minimaps/icons from local override/maps/*.tga and
         game/maps/*.s2z into git-ignored games/dawnbringer-overlay/images/maps/ so the Web
         Portal serves 100% hydrated map minimaps locally while shipping 0 retail bytes to GitHub.

.PARAMETER GameDir
    Path to your local Heroes of Newerth client directory (containing hon_x64.exe / game/resources0.s2z).
    Defaults to "games/client".

.PARAMETER ServerDir
    Optional path to your local dedicated server directory. Defaults to "games/server".

.PARAMETER OverlayDir
    Destination overlay directory mounted ahead of wwwroot by DAWNBRINGER.WebPortal.UI.
    Defaults to "games/dawnbringer-overlay" (git-ignored and excluded from public GitHub exports).

.PARAMETER DryRun
    Validates local game archives and prints planned actions without writing files or secrets.

.EXAMPLE
    .\scripts\vfs\Hydrate-LocalGameAssets.ps1 -GameDir "C:\Games\Heroes of Newerth"
    .\scripts\vfs\Hydrate-LocalGameAssets.ps1 -DryRun
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$GameDir = "games/client",

    [Parameter(Mandatory = $false)]
    [string]$ServerDir = "games/server",

    [Parameter(Mandatory = $false)]
    [string]$OverlayDir = "games/dawnbringer-overlay",

    [Parameter(Mandatory = $false)]
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..\..")).Path
$resolvedGameDir = if ([System.IO.Path]::IsPathRooted($GameDir)) { $GameDir } else { Join-Path $repoRoot $GameDir }
$resolvedServerDir = if ([System.IO.Path]::IsPathRooted($ServerDir)) { $ServerDir } else { Join-Path $repoRoot $ServerDir }
$resolvedOverlayDir = if ([System.IO.Path]::IsPathRooted($OverlayDir)) { $OverlayDir } else { Join-Path $repoRoot $OverlayDir }

Write-Host "[BYOA] Project KONGOR V -- Local Bring-Your-Own-Assets Hydration" -ForegroundColor Cyan
Write-Host "[BYOA] Repository Root : $repoRoot"
Write-Host "[BYOA] Target GameDir  : $resolvedGameDir"
Write-Host "[BYOA] Target Overlay  : $resolvedOverlayDir"

$res0Candidates = @(
    (Join-Path $resolvedGameDir "game\resources0.s2z"),
    (Join-Path $resolvedGameDir "resources0.s2z")
)
$res0Path = $res0Candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

if (-not $res0Path) {
    Write-Host "[BYOA] Actionable Notice: Could not find 'game/resources0.s2z' under '$resolvedGameDir'." -ForegroundColor Yellow
    Write-Host "[BYOA] How to fix: Point -GameDir to your local Heroes of Newerth (v4.10.1) folder, e.g.:" -ForegroundColor Yellow
    Write-Host "       .\scripts\vfs\Hydrate-LocalGameAssets.ps1 -GameDir 'C:\Games\Heroes of Newerth'" -ForegroundColor Green
    exit 2
}

Write-Host "[BYOA] Verified local archive: $res0Path" -ForegroundColor Green

Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.Drawing

if (-not ("KongorByoaMapHydrator" -as [type])) {
    Add-Type -ReferencedAssemblies @("System.Drawing", "System.IO.Compression", "System.IO.Compression.FileSystem") -TypeDefinition @"
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

public static class KongorByoaMapHydrator
{
    public static void ReadMapPadding(string s2zPath, out float padLeft, out float padRight, out float padTop, out float padBottom)
    {
        padLeft = 0f; padRight = 0f; padTop = 0f; padBottom = 0f;
        if (string.IsNullOrEmpty(s2zPath) || !File.Exists(s2zPath))
            return;

        using (ZipArchive zip = ZipFile.OpenRead(s2zPath))
        {
            ReadMapPaddingFromZip(zip, out padLeft, out padRight, out padTop, out padBottom);
        }
    }

    private static void ReadMapPaddingFromZip(ZipArchive zip, out float padLeft, out float padRight, out float padTop, out float padBottom)
    {
        padLeft = 0f; padRight = 0f; padTop = 0f; padBottom = 0f;
        byte[] wcBytes = ReadEntry(zip, "worldconfig");
        if (wcBytes == null || wcBytes.Length < 4)
            return;

        string xml = (wcBytes.Length >= 2 && wcBytes[0] == 0xFF && wcBytes[1] == 0xFE)
            ? Encoding.Unicode.GetString(wcBytes)
            : Encoding.UTF8.GetString(wcBytes);

        padLeft = ParseAttrFloat(xml, "minimappaddingleft");
        padRight = ParseAttrFloat(xml, "minimappaddingright");
        padTop = ParseAttrFloat(xml, "minimappaddingtop");
        padBottom = ParseAttrFloat(xml, "minimappaddingbottom");
    }

    private static float ParseAttrFloat(string xml, string attrName)
    {
        Match m = Regex.Match(xml, attrName + "\\s*=\\s*\"([^\"]+)\"", RegexOptions.IgnoreCase);
        if (!m.Success) return 0f;
        float val;
        if (float.TryParse(m.Groups[1].Value, NumberStyles.Float, CultureInfo.InvariantCulture, out val))
            return Math.Max(0f, Math.Min(0.47f, val));
        return 0f;
    }

    public static bool FlipVerticallyAndCropPng(string srcPngPath, string outPngPath, float padLeft, float padRight, float padTop, float padBottom)
    {
        if (!File.Exists(srcPngPath)) return false;
        string dir = Path.GetDirectoryName(outPngPath);
        if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
            Directory.CreateDirectory(dir);

        using (Bitmap src = new Bitmap(srcPngPath))
        {
            Color corner = src.GetPixel(Math.Min(2, src.Width - 1), Math.Min(2, src.Height - 1));
            if (corner.R > 50 || corner.G > 50 || corner.B > 50)
                return false;
            src.RotateFlip(RotateFlipType.RotateNoneFlipY);
            const int targetSize = 512;
            float srcX = padLeft * src.Width;
            float srcY = padTop * src.Height;
            float srcW = Math.Max(16f, (1.0f - padLeft - padRight) * src.Width);
            float srcH = Math.Max(16f, (1.0f - padTop - padBottom) * src.Height);

            using (Bitmap cropped = new Bitmap(targetSize, targetSize, PixelFormat.Format32bppArgb))
            using (Graphics g = Graphics.FromImage(cropped))
            {
                g.Clear(Color.FromArgb(255, 9, 13, 22));
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.SmoothingMode = SmoothingMode.HighQuality;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.DrawImage(src, new RectangleF(0f, 0f, targetSize, targetSize), new RectangleF(srcX, srcY, srcW, srcH), GraphicsUnit.Pixel);
                cropped.Save(outPngPath, ImageFormat.Png);
            }
        }
        return true;
    }

    public static bool ConvertTgaToPng(string tgaPath, string outPngPath, float padLeft = 0f, float padRight = 0f, float padTop = 0f, float padBottom = 0f)
    {
        byte[] bytes = File.ReadAllBytes(tgaPath);
        if (bytes.Length < 18) return false;

        int idLength = bytes[0];
        int colorMapType = bytes[1];
        int imageType = bytes[2];
        int width = BitConverter.ToUInt16(bytes, 12);
        int height = BitConverter.ToUInt16(bytes, 14);
        int bpp = bytes[16];
        byte descriptor = bytes[17];

        if (colorMapType != 0 || width <= 0 || height <= 0 || (bpp != 24 && bpp != 32))
            return false;
        if (imageType != 2 && imageType != 10)
            return false;

        // K2 CBitmap::LoadTGA maps TGA origin bit (0x20) to OpenGL world Y=0 (South / screen bottom).
        // Therefore top-down web canvas Y=0 (North) is the exact inverse: (descriptor & 0x20) == 0.
        bool screenTopOrigin = (descriptor & 0x20) == 0;
        int bytesPerPixel = bpp / 8;
        int pixelCount = width * height;
        byte[] bgra = new byte[pixelCount * 4];

        int srcOffset = 18 + idLength;
        if (imageType == 2)
        {
            for (int i = 0; i < pixelCount && srcOffset + bytesPerPixel <= bytes.Length; i++)
            {
                int px = i % width;
                int py = i / width;
                int dstY = screenTopOrigin ? py : (height - 1 - py);
                int dstIdx = (dstY * width + px) * 4;
                bgra[dstIdx] = bytes[srcOffset];
                bgra[dstIdx + 1] = bytes[srcOffset + 1];
                bgra[dstIdx + 2] = bytes[srcOffset + 2];
                bgra[dstIdx + 3] = 255;
                srcOffset += bytesPerPixel;
            }
        }
        else
        {
            int pixelIndex = 0;
            while (pixelIndex < pixelCount && srcOffset < bytes.Length)
            {
                byte packetHeader = bytes[srcOffset++];
                int runLength = (packetHeader & 0x7F) + 1;
                if ((packetHeader & 0x80) != 0)
                {
                    if (srcOffset + bytesPerPixel > bytes.Length) break;
                    byte b = bytes[srcOffset];
                    byte g = bytes[srcOffset + 1];
                    byte r = bytes[srcOffset + 2];
                    srcOffset += bytesPerPixel;
                    for (int k = 0; k < runLength && pixelIndex < pixelCount; k++, pixelIndex++)
                    {
                        int px = pixelIndex % width;
                        int py = pixelIndex / width;
                        int dstY = screenTopOrigin ? py : (height - 1 - py);
                        int dstIdx = (dstY * width + px) * 4;
                        bgra[dstIdx] = b;
                        bgra[dstIdx + 1] = g;
                        bgra[dstIdx + 2] = r;
                        bgra[dstIdx + 3] = 255;
                    }
                }
                else
                {
                    for (int k = 0; k < runLength && pixelIndex < pixelCount && srcOffset + bytesPerPixel <= bytes.Length; k++, pixelIndex++)
                    {
                        int px = pixelIndex % width;
                        int py = pixelIndex / width;
                        int dstY = screenTopOrigin ? py : (height - 1 - py);
                        int dstIdx = (dstY * width + px) * 4;
                        bgra[dstIdx] = bytes[srcOffset];
                        bgra[dstIdx + 1] = bytes[srcOffset + 1];
                        bgra[dstIdx + 2] = bytes[srcOffset + 2];
                        bgra[dstIdx + 3] = 255;
                        srcOffset += bytesPerPixel;
                    }
                }
            }
        }

        SaveBgraPng(bgra, width, height, outPngPath, padLeft, padRight, padTop, padBottom);
        return true;
    }

    public static bool RenderK2MapArchiveMinimap(string s2zPath, string outPngPath)
    {
        using (ZipArchive zip = ZipFile.OpenRead(s2zPath))
        {
            float padLeft, padRight, padTop, padBottom;
            ReadMapPaddingFromZip(zip, out padLeft, out padRight, out padTop, out padBottom);

            // 1. Prefer embedded minimap.tga inside archive if present
            foreach (ZipArchiveEntry entry in zip.Entries)
            {
                string fn = entry.FullName.Replace('\\', '/');
                if (fn.EndsWith("minimap.tga", StringComparison.OrdinalIgnoreCase) ||
                    fn.Equals("minimap_large.tga", StringComparison.OrdinalIgnoreCase))
                {
                    string tmpTga = Path.Combine(Path.GetTempPath(), "kongor_minimap_" + Guid.NewGuid().ToString("N") + ".tga");
                    try
                    {
                        entry.ExtractToFile(tmpTga, true);
                        if (ConvertTgaToPng(tmpTga, outPngPath, padLeft, padRight, padTop, padBottom))
                            return true;
                    }
                    finally
                    {
                        if (File.Exists(tmpTga)) File.Delete(tmpTga);
                    }
                }
            }

            // 2. Render authentic top-down shaded terrain minimap from K2 vertexcolormap + heightmap + tilecliffmap + vertexblockermap
            byte[] vcBytes = ReadEntry(zip, "vertexcolormap");
            byte[] hmBytes = ReadEntry(zip, "heightmap");
            if (vcBytes == null || vcBytes.Length < 16 || hmBytes == null || hmBytes.Length < 16)
                return false;

            int vw = Math.Abs(BitConverter.ToInt32(vcBytes, 0));
            int vh = Math.Abs(BitConverter.ToInt32(vcBytes, 4));
            if (vw <= 2 || vh <= 2 || vcBytes.Length < 8 + vw * vh * 4)
                return false;

            int rawHw = BitConverter.ToInt32(hmBytes, 0);
            int hw = Math.Abs(rawHw);
            int hh = Math.Abs(BitConverter.ToInt32(hmBytes, 4));
            int hn = hw * hh;
            float[] heights = new float[hn];
            float minH = float.MaxValue;
            float maxH = float.MinValue;

            if (rawHw < 0 && hmBytes.Length >= 8 + hn * 3)
            {
                for (int i = 0; i < hn; i++)
                {
                    int packed = (hmBytes[8 + 2 * hn + i] << 16) | (hmBytes[8 + hn + i] << 8) | hmBytes[8 + i];
                    float h = (packed / 256.0f) - 32768.0f;
                    heights[i] = h;
                    if (h < minH) minH = h;
                    if (h > maxH) maxH = h;
                }
            }
            else if (hmBytes.Length >= 8 + hn * 4)
            {
                for (int i = 0; i < hn; i++)
                {
                    float h = BitConverter.ToSingle(hmBytes, 8 + i * 4);
                    heights[i] = h;
                    if (h < minH) minH = h;
                    if (h > maxH) maxH = h;
                }
            }

            float hSpan = Math.Max(64.0f, maxH - minH);
            byte[] cliffBytes = ReadEntry(zip, "tilecliffmap");
            int cw = (cliffBytes != null && cliffBytes.Length >= 8) ? Math.Abs(BitConverter.ToInt32(cliffBytes, 0)) : 0;
            int ch = (cliffBytes != null && cliffBytes.Length >= 8) ? Math.Abs(BitConverter.ToInt32(cliffBytes, 4)) : 0;

            byte[] blockerBytes = ReadEntry(zip, "vertexblockermap");
            int bw = (blockerBytes != null && blockerBytes.Length >= 8) ? Math.Abs(BitConverter.ToInt32(blockerBytes, 0)) : 0;
            int bh = (blockerBytes != null && blockerBytes.Length >= 8) ? Math.Abs(BitConverter.ToInt32(blockerBytes, 4)) : 0;

            const int outSize = 512;
            byte[] bgra = new byte[outSize * outSize * 4];
            float spanX = Math.Max(0.05f, 1.0f - padLeft - padRight);
            float spanY = Math.Max(0.05f, 1.0f - padTop - padBottom);

            for (int py = 0; py < outSize; py++)
            {
                float screenV = py / (float)(outSize - 1);
                float vNorm = Math.Min(1.0f, Math.Max(0.0f, (1.0f - padTop) - screenV * spanY));
                int gy = Math.Min(vh - 1, Math.Max(0, (int)Math.Round(vNorm * (vh - 1))));
                int hy = Math.Min(hh - 1, Math.Max(0, (int)Math.Round(vNorm * (hh - 1))));

                for (int px = 0; px < outSize; px++)
                {
                    float screenU = px / (float)(outSize - 1);
                    float uNorm = Math.Min(1.0f, Math.Max(0.0f, padLeft + screenU * spanX));
                    int gx = Math.Min(vw - 1, Math.Max(0, (int)Math.Round(uNorm * (vw - 1))));
                    int hx = Math.Min(hw - 1, Math.Max(0, (int)Math.Round(uNorm * (hw - 1))));

                    int vcOff = 8 + (gy * vw + gx) * 4;
                    float vr = vcBytes[vcOff] / 255.0f;
                    float vg = vcBytes[vcOff + 1] / 255.0f;
                    float vb = vcBytes[vcOff + 2] / 255.0f;

                    float hCur = heights[hy * hw + hx];
                    float elevT = Math.Min(1.0f, Math.Max(0.0f, (hCur - minH) / hSpan));

                    // Base HoN tactical terrain palette blended across elevation bands (riverbed -> verdant ground -> stone plateau)
                    float baseR, baseG, baseB;
                    if (elevT < 0.28f)
                    {
                        float t = elevT / 0.28f;
                        baseR = 38.0f + t * 30.0f;
                        baseG = 66.0f + t * 34.0f;
                        baseB = 74.0f - t * 14.0f;
                    }
                    else if (elevT < 0.68f)
                    {
                        float t = (elevT - 0.28f) / 0.40f;
                        baseR = 68.0f + t * 34.0f;
                        baseG = 100.0f + t * 10.0f;
                        baseB = 60.0f + t * 14.0f;
                    }
                    else
                    {
                        float t = (elevT - 0.68f) / 0.32f;
                        baseR = 102.0f + t * 32.0f;
                        baseG = 110.0f + t * 18.0f;
                        baseB = 74.0f + t * 24.0f;
                    }

                    // Directional sun hillshading from heightmap gradient
                    int hxL = Math.Max(0, hx - 1);
                    int hxR = Math.Min(hw - 1, hx + 1);
                    int hyD = Math.Max(0, hy - 1);
                    int hyU = Math.Min(hh - 1, hy + 1);
                    float dx = (heights[hy * hw + hxR] - heights[hy * hw + hxL]) * 0.035f;
                    float dy = (heights[hyU * hw + hx] - heights[hyD * hw + hx]) * 0.035f;
                    float nx = -dx;
                    float ny = -dy;
                    float nz = 1.0f;
                    float invLen = 1.0f / (float)Math.Sqrt(nx * nx + ny * ny + nz * nz);
                    nx *= invLen; ny *= invLen; nz *= invLen;
                    float shade = Math.Max(0.42f, Math.Min(1.32f, 0.30f + Math.Max(0.0f, nx * -0.48f + ny * 0.48f + nz * 0.73f)));

                    float r = baseR * (0.22f + 0.78f * vr) * shade;
                    float g = baseG * (0.22f + 0.78f * vg) * shade;
                    float b = baseB * (0.22f + 0.78f * vb) * shade;

                    // Darken out-of-bounds black vertex color regions cleanly
                    if (vr < 0.04f && vg < 0.04f && vb < 0.04f)
                    {
                        r = 12.0f + elevT * 10.0f;
                        g = 16.0f + elevT * 12.0f;
                        b = 24.0f + elevT * 16.0f;
                    }
                    else
                    {
                        // Overlay forest/impassable canopy blockers
                        if (bw > 0 && bh > 0)
                        {
                            int bx = Math.Min(bw - 1, (int)(uNorm * (bw - 1)));
                            int by = Math.Min(bh - 1, (int)(vNorm * (bh - 1)));
                            int bOff = 8 + by * bw + bx;
                            if (bOff < blockerBytes.Length && blockerBytes[bOff] != 0)
                            {
                                r = r * 0.52f + 14.0f;
                                g = g * 0.62f + 28.0f;
                                b = b * 0.48f + 14.0f;
                            }
                        }

                        // Overlay cliff edges
                        if (cw > 0 && ch > 0)
                        {
                            int cx = Math.Min(cw - 1, (int)(uNorm * (cw - 1)));
                            int cy = Math.Min(ch - 1, (int)(vNorm * (ch - 1)));
                            int cOff = 8 + cy * cw + cx;
                            if (cOff < cliffBytes.Length && cliffBytes[cOff] != 0)
                            {
                                r = r * 0.45f + 42.0f;
                                g = g * 0.45f + 38.0f;
                                b = b * 0.45f + 36.0f;
                            }
                        }
                    }

                    int dstIdx = (py * outSize + px) * 4;
                    bgra[dstIdx] = ClampByte(b);
                    bgra[dstIdx + 1] = ClampByte(g);
                    bgra[dstIdx + 2] = ClampByte(r);
                    bgra[dstIdx + 3] = 255;
                }
            }

            SaveBgraPng(bgra, outSize, outSize, outPngPath, 0f, 0f, 0f, 0f);
            return true;
        }
    }

    private static byte ClampByte(float v)
    {
        if (v <= 0.0f) return 0;
        if (v >= 255.0f) return 255;
        return (byte)Math.Round(v);
    }

    private static byte[] ReadEntry(ZipArchive zip, string entryName)
    {
        foreach (ZipArchiveEntry e in zip.Entries)
        {
            if (string.Equals(e.FullName, entryName, StringComparison.OrdinalIgnoreCase))
            {
                using (Stream s = e.Open())
                using (MemoryStream ms = new MemoryStream())
                {
                    s.CopyTo(ms);
                    return ms.ToArray();
                }
            }
        }
        return null;
    }

    private static void SaveBgraPng(byte[] bgra, int width, int height, string outPngPath, float padLeft, float padRight, float padTop, float padBottom)
    {
        string dir = Path.GetDirectoryName(outPngPath);
        if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
            Directory.CreateDirectory(dir);

        using (Bitmap bmp = new Bitmap(width, height, PixelFormat.Format32bppArgb))
        {
            BitmapData data = bmp.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
            try
            {
                for (int y = 0; y < height; y++)
                {
                    IntPtr rowPtr = IntPtr.Add(data.Scan0, y * data.Stride);
                    Marshal.Copy(bgra, y * width * 4, rowPtr, width * 4);
                }
            }
            finally
            {
                bmp.UnlockBits(data);
            }

            bool hasPadding = (padLeft > 0.005f || padRight > 0.005f || padTop > 0.005f || padBottom > 0.005f)
                              && (padLeft + padRight < 0.92f)
                              && (padTop + padBottom < 0.92f);
            if (!hasPadding)
            {
                bmp.Save(outPngPath, ImageFormat.Png);
                return;
            }

            const int targetSize = 512;
            float srcX = padLeft * width;
            float srcY = padTop * height;
            float srcW = Math.Max(16f, (1.0f - padLeft - padRight) * width);
            float srcH = Math.Max(16f, (1.0f - padTop - padBottom) * height);

            using (Bitmap cropped = new Bitmap(targetSize, targetSize, PixelFormat.Format32bppArgb))
            using (Graphics g = Graphics.FromImage(cropped))
            {
                g.Clear(Color.FromArgb(255, 9, 13, 22));
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.SmoothingMode = SmoothingMode.HighQuality;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.DrawImage(
                    bmp,
                    new RectangleF(0f, 0f, targetSize, targetSize),
                    new RectangleF(srcX, srcY, srcW, srcH),
                    GraphicsUnit.Pixel);
                cropped.Save(outPngPath, ImageFormat.Png);
            }
        }
    }
}
"@
}

$zip = [System.IO.Compression.ZipFile]::OpenRead($res0Path)
try {
    $strEntry = $zip.Entries | Where-Object { $_.FullName -ieq 'stringtables/entities_en.str' } | Select-Object -First 1
    $entryCount = $zip.Entries.Count
    Write-Host "[BYOA] Archive readable ($entryCount entries; entities_en.str present: $([bool]$strEntry))." -ForegroundColor Green

    $mapsArchiveDir = Join-Path $resolvedGameDir "game\maps"
    $overrideMapsDir = Join-Path $resolvedGameDir "override\maps"
    $wwwrootMapsDir = Join-Path $repoRoot "src\services\web-ui\wwwroot\images\maps"
    $overlayMapsDir = Join-Path $resolvedOverlayDir "images\maps"

    $mapArchives = if (Test-Path -LiteralPath $mapsArchiveDir -PathType Container) {
        @(Get-ChildItem -LiteralPath $mapsArchiveDir -Filter "*.s2z" -File | Sort-Object Name)
    } else {
        @()
    }
    Write-Host "[BYOA] Discovered $($mapArchives.Count) map archives under '$mapsArchiveDir'." -ForegroundColor Green

    if ($DryRun) {
        Write-Host "[BYOA] DryRun complete -- 0 files or User Secrets modified." -ForegroundColor Cyan
        exit 0
    }

    $kongorPs1 = Join-Path $repoRoot "kongor.ps1"
    if (Test-Path -LiteralPath $kongorPs1 -PathType Leaf) {
        Write-Host "[BYOA] Registering GameClientPath in local User Secrets..." -ForegroundColor Cyan
        & powershell -NoProfile -ExecutionPolicy Bypass -File $kongorPs1 secret set "GameClientPath" $resolvedGameDir | Out-Null
        if (Test-Path -LiteralPath $resolvedServerDir -PathType Container) {
            & powershell -NoProfile -ExecutionPolicy Bypass -File $kongorPs1 secret set "GameServerPath" $resolvedServerDir | Out-Null
        }
    }

    if ($null -ne $strEntry) {
        New-Item -ItemType Directory -Force -Path $resolvedOverlayDir | Out-Null
        $abDest = Join-Path $resolvedOverlayDir "ability_metadata.json"
        $map = [ordered]@{}
        $stream = $strEntry.Open()
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8, $true)
        try {
            while (-not $reader.EndOfStream) {
                $line = $reader.ReadLine()
                if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith("//")) { continue }
                if ($line -match '^\s*([^\s]+)\s+(.+?)\s*$') {
                    $k = $Matches[1].Trim()
                    $v = $Matches[2].Trim()
                    if (-not [string]::IsNullOrEmpty($k)) {
                        $map[$k] = $v
                    }
                }
            }
        } finally {
            $reader.Dispose()
            $stream.Dispose()
        }

        if ($map.Count -gt 100) {
            $jsonOut = $map | ConvertTo-Json -Depth 4
            [System.IO.File]::WriteAllText($abDest, $jsonOut, (New-Object System.Text.UTF8Encoding($false)))
            Write-Host "[BYOA] Hydrated $($map.Count) localized string entries into local '$abDest'." -ForegroundColor Green
        }
    }

    # Hydrate all 36 arena & custom map minimaps and map icons into git-ignored games/dawnbringer-overlay/images/maps/
    New-Item -ItemType Directory -Force -Path $overlayMapsDir | Out-Null
    $hydratedFromTga = 0
    $hydratedFromS2z = 0
    $hydratedAliases = 0
    $forceOverlayRehydrateSlugs = @('devowars', 'grimmscrossing', 'riftwars', 'prophets')

    foreach ($mapS2z in $mapArchives) {
        $slug = $mapS2z.BaseName.ToLowerInvariant()
        $wwwrootMinimap = Join-Path $wwwrootMapsDir "minimap_$slug.png"
        $wwwrootIcon = Join-Path $wwwrootMapsDir "$slug.png"
        $overlayMinimap = Join-Path $overlayMapsDir "minimap_$slug.png"
        $overlayIcon = Join-Path $overlayMapsDir "$slug.png"

        # If wwwroot already has an accurately oriented & cropped minimap_<slug>.png, preserve it and ensure <slug>.png icon parity exists
        if ((Test-Path -LiteralPath $wwwrootMinimap -PathType Leaf) -and ($forceOverlayRehydrateSlugs -notcontains $slug)) {
            if (-not (Test-Path -LiteralPath $wwwrootIcon -PathType Leaf) -and -not (Test-Path -LiteralPath $overlayIcon -PathType Leaf)) {
                Copy-Item -LiteralPath $wwwrootMinimap -Destination $overlayIcon -Force
                $hydratedAliases++
            }
            continue
        }

        [float]$padLeft = 0; [float]$padRight = 0; [float]$padTop = 0; [float]$padBottom = 0
        [KongorByoaMapHydrator]::ReadMapPadding($mapS2z.FullName, [ref]$padLeft, [ref]$padRight, [ref]$padTop, [ref]$padBottom)

        # Check local override/maps/<slug>/minimap.tga first
        $overrideTgaCandidates = @(
            (Join-Path $overrideMapsDir "$slug\minimap.tga"),
            (Join-Path $overrideMapsDir "$slug\minimap_large.tga")
        )
        $overrideTga = $overrideTgaCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

        if ($overrideTga) {
            if ([KongorByoaMapHydrator]::ConvertTgaToPng($overrideTga, $overlayMinimap, $padLeft, $padRight, $padTop, $padBottom)) {
                Copy-Item -LiteralPath $overlayMinimap -Destination $overlayIcon -Force
                if ($slug -eq 'grimmscrossing') {
                    Copy-Item -LiteralPath $overlayMinimap -Destination (Join-Path $overlayMapsDir "minimap_grimmscross.png") -Force
                    Copy-Item -LiteralPath $overlayMinimap -Destination (Join-Path $overlayMapsDir "grimmscross.png") -Force
                }
                $hydratedFromTga++
                continue
            }
        }

        # For retail DDS-sourced wwwroot maps whose legacy export was OpenGL bottom-up uncropped, flip Y & crop cleanly
        if (($slug -in @('grimmscrossing', 'riftwars', 'prophets')) -and (Test-Path -LiteralPath $wwwrootMinimap -PathType Leaf)) {
            if ([KongorByoaMapHydrator]::FlipVerticallyAndCropPng($wwwrootMinimap, $overlayMinimap, $padLeft, $padRight, $padTop, $padBottom)) {
                Copy-Item -LiteralPath $overlayMinimap -Destination $overlayIcon -Force
                if ($slug -eq 'grimmscrossing') {
                    Copy-Item -LiteralPath $overlayMinimap -Destination (Join-Path $overlayMapsDir "minimap_grimmscross.png") -Force
                    Copy-Item -LiteralPath $overlayMinimap -Destination (Join-Path $overlayMapsDir "grimmscross.png") -Force
                }
                $hydratedFromTga++
                continue
            }
        }

        # Otherwise render top-down shaded terrain minimap directly from the .s2z map archive
        if ([KongorByoaMapHydrator]::RenderK2MapArchiveMinimap($mapS2z.FullName, $overlayMinimap)) {
            Copy-Item -LiteralPath $overlayMinimap -Destination $overlayIcon -Force
            if ($slug -eq 'grimmscrossing') {
                Copy-Item -LiteralPath $overlayMinimap -Destination (Join-Path $overlayMapsDir "minimap_grimmscross.png") -Force
                Copy-Item -LiteralPath $overlayMinimap -Destination (Join-Path $overlayMapsDir "grimmscross.png") -Force
            }
            $hydratedFromS2z++
        }
    }

    # Ensure ctf.png / minimap_ctf.png aliases point cleanly to capturetheflag when present
    $ctfSrc = @(
        (Join-Path $wwwrootMapsDir "minimap_capturetheflag.png"),
        (Join-Path $overlayMapsDir "minimap_capturetheflag.png")
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

    if ($ctfSrc) {
        foreach ($aliasFile in @("ctf.png", "minimap_ctf.png")) {
            $destAlias = Join-Path $overlayMapsDir $aliasFile
            if (-not (Test-Path -LiteralPath $destAlias -PathType Leaf)) {
                Copy-Item -LiteralPath $ctfSrc -Destination $destAlias -Force
                $hydratedAliases++
            }
        }
    }

    Write-Host "[BYOA] Hydrated map minimaps into '$overlayMapsDir': $hydratedFromTga from override TGA, $hydratedFromS2z from .s2z terrain, $hydratedAliases icon/alias copies." -ForegroundColor Green
} finally {
    $zip.Dispose()
}

Write-Host "[BYOA] Local hydration complete. Your local assets stay git-ignored/excluded from public exports." -ForegroundColor Green
exit 0
