# HP Elite Folio - Local Windows Firmware Extractor (read-only on C:\)
# Works both when run as a .ps1 file (e.g. via EXTRACT_FIRMWARE.bat) AND
# when pasted directly into any PowerShell window or run via `irm ... | iex`.
# No Administrator rights required.

$ErrorActionPreference = 'SilentlyContinue'

$ZapSha   = '02dae5367e3dd77690db5a7181e1fe808b078da1afdd04825a10a29222a0fc5a'
$ZapSize  = 14240
$WifiSha  = 'c86f545b3fd0bad27e06a80880ec031a82b5175bbd3b056eb1cfebe2f6321d22'
$WifiSize = 57900

# If executed as a file (e.g. on FOLIO_FW USB), save next to the script in .\firmware
# If pasted into PowerShell or run via `irm ... | iex`, save on the user's Desktop\hp-elite-folio-firmware
if ($PSScriptRoot) {
    $DestDir = Join-Path $PSScriptRoot 'firmware'
} else {
    $DesktopDir = [Environment]::GetFolderPath('Desktop')
    if (-not $DesktopDir) { $DesktopDir = (Get-Location).Path }
    $DestDir = Join-Path $DesktopDir 'hp-elite-folio-firmware'
}

if (-not (Test-Path $DestDir)) {
    New-Item -ItemType Directory -Path $DestDir -Force | Out-Null
}
$DestDir = (Resolve-Path $DestDir).Path

$SearchRoots = @(
    'C:\Windows\System32\DriverStore\FileRepository',
    'C:\Windows\System32\drivers',
    'C:\Windows\Firmware'
) | Where-Object { Test-Path $_ }

Write-Host 'Scanning your local Windows DriverStore (this takes ~5-15 seconds)...' -ForegroundColor Cyan
Write-Host "Output directory: $DestDir"
Write-Host ''

$ZapFound     = $null
$ZapExact     = $false
$ZapFallback  = $null
$WifiFound    = $null
$WifiExact    = $false
$WifiFallback = $null

foreach ($root in $SearchRoots) {
    $files = Get-ChildItem -Path $root -Recurse -File -ErrorAction SilentlyContinue
    foreach ($f in $files) {
        $nameLower = $f.Name.ToLowerInvariant()

        # 1. Adreno 680 GPU ZAP shader (qcdxkmsuc8180.mbn)
        if (-not $ZapExact) {
            if ($f.Length -eq $ZapSize -or $nameLower -eq 'qcdxkmsuc8180.mbn') {
                $h = (Get-FileHash -Path $f.FullName -Algorithm SHA256 -ErrorAction SilentlyContinue).Hash
                if ($h -and $h.ToLowerInvariant() -eq $ZapSha) {
                    $ZapFound = $f.FullName
                    $ZapExact = $true
                } elseif ($nameLower -eq 'qcdxkmsuc8180.mbn' -and $f.Length -ge 4096 -and $f.Length -le 65536 -and -not $ZapFallback) {
                    $ZapFallback = $f.FullName
                }
            }
        }

        # 2. QCA6390 Wi-Fi Board Data (board.bin / bdwlan*)
        if (-not $WifiExact) {
            if ($f.Length -eq $WifiSize -or $nameLower -like 'bdwlan*' -or $nameLower -eq 'board.bin') {
                $h = (Get-FileHash -Path $f.FullName -Algorithm SHA256 -ErrorAction SilentlyContinue).Hash
                if ($h -and $h.ToLowerInvariant() -eq $WifiSha) {
                    $WifiFound = $f.FullName
                    $WifiExact = $true
                } elseif (($nameLower -in @('bdwlan.b17', 'bdwlan.b23', 'bdwlan.bin', 'board.bin')) -and -not $WifiFallback) {
                    $WifiFallback = $f.FullName
                }
            }
        }

        if ($ZapExact -and $WifiExact) { break }
    }
    if ($ZapExact -and $WifiExact) { break }
}

if (-not $ZapFound -and $ZapFallback)   { $ZapFound  = $ZapFallback }
if (-not $WifiFound -and $WifiFallback) { $WifiFound = $WifiFallback }

$okCount = 0
$savedFiles = @()

if ($ZapFound) {
    $zapDst = Join-Path $DestDir 'qcdxkmsuc8180.mbn'
    Copy-Item -Path $ZapFound -Destination $zapDst -Force
    $tag = if ($ZapExact) { 'SHA-256 verified' } else { 'matched by filename (newer Windows revision)' }
    Write-Host "[OK] GPU Firmware   -> $zapDst ($tag)" -ForegroundColor Green
    Write-Host "     Source: $ZapFound" -ForegroundColor DarkGray
    $savedFiles += $zapDst
    $okCount++
} else {
    Write-Host '[MISSING] Adreno 680 GPU firmware (qcdxkmsuc8180.mbn) was not found.' -ForegroundColor Red
}

if ($WifiFound) {
    $wifiDst = Join-Path $DestDir 'board.bin'
    Copy-Item -Path $WifiFound -Destination $wifiDst -Force
    $tag = if ($WifiExact) { 'SHA-256 verified' } else { 'matched by filename (newer Windows revision)' }
    Write-Host "[OK] Wi-Fi Firmware -> $wifiDst ($tag)" -ForegroundColor Green
    Write-Host "     Source: $WifiFound" -ForegroundColor DarkGray
    $savedFiles += $wifiDst
    $okCount++
} else {
    Write-Host '[MISSING] QCA6390 Wi-Fi board file (board.bin / bdwlan*) was not found.' -ForegroundColor Red
}

Write-Host ''
if ($okCount -eq 2) {
    Write-Host '============================================================================' -ForegroundColor Green
    Write-Host '  SUCCESS! Both firmware files have been extracted.' -ForegroundColor Green
    Write-Host "  Folder: $DestDir" -ForegroundColor Green
    foreach ($sf in $savedFiles) {
        Write-Host "    - $sf" -ForegroundColor Green
    }
    Write-Host '' -ForegroundColor Green
    Write-Host '  Copy both files into your cloned hp-elite-folio-linux/ directory on Linux' -ForegroundColor Green
    Write-Host '  (and keep a personal backup copy).' -ForegroundColor Green
    Write-Host '============================================================================' -ForegroundColor Green
    if ($PSScriptRoot) { exit 0 }
} else {
    Write-Host '============================================================================' -ForegroundColor Yellow
    Write-Host '  INCOMPLETE: One or more firmware files were not found automatically.' -ForegroundColor Yellow
    Write-Host '  Make sure you run this script directly on your HP Elite Folio in Windows.' -ForegroundColor Yellow
    Write-Host '============================================================================' -ForegroundColor Yellow
    if ($PSScriptRoot) { exit 1 }
}
