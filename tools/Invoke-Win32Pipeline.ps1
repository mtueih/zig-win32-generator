#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Runs the four-stage win32metadata-to-Zig-package pipeline.
#>
[CmdletBinding()]
param(
    [string]$LockPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'lock.json'),
    [string]$CacheDir = (Join-Path (Split-Path -Parent $PSScriptRoot) '.cache/win32metadata'),
    [string]$WinmdDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'zig-out/winmd'),
    [string]$IrDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'zig-out/ir'),
    [string]$LibraryDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'zig-out/library'),
    [string]$PackageDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'zig-out/package'),
    [string]$ReportDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'zig-out/reports'),
    [switch]$SkipPackage
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments)
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Exe failed with exit code $LASTEXITCODE"
    }
}

function Resolve-Dotnet {
    $candidates = @()
    if ($env:DOTNET_ROOT) { $candidates += (Join-Path $env:DOTNET_ROOT 'dotnet.exe') }
    $command = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($null -ne $command) { $candidates += $command.Source }
    $candidates += (Join-Path $HOME '.dotnet/dotnet.exe')
    $candidates += (Join-Path $HOME 'scoop/apps/dotnet-sdk-lts/current/dotnet.exe')
    $candidates += (Join-Path $HOME 'scoop/apps/dotnet-sdk/current/dotnet.exe')
    $candidates += 'C:\Program Files\dotnet\dotnet.exe'
    foreach ($candidate in ($candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -Unique)) {
        $sdks = & $candidate --list-sdks 2>$null
        if ($LASTEXITCODE -eq 0 -and ($sdks | Select-String -Pattern '^10\.' -Quiet)) {
            return $candidate
        }
    }
    throw 'A .NET 10 SDK is required by the exporter but was not found.'
}

$lock = & (Join-Path $PSScriptRoot 'Get-Lock.ps1') -Path $LockPath
$metadataVersion = $lock.Win32metadataVersion
$nupkgSha256 = $lock.Win32metadataNupkgSha256
$zigVersion = $lock.ZigVersion
$packageFloor = $lock.PackageMinimumZigVersion

$null = New-Item -ItemType Directory -Path $ReportDir -Force

$nupkgPath = & (Join-Path $PSScriptRoot 'Get-Win32MetadataPackage.ps1') `
    -Version $metadataVersion -NupkgSha256 $nupkgSha256 -CacheDir $CacheDir
$nupkgPath = [string]$nupkgPath

& (Join-Path $PSScriptRoot 'Expand-Win32MetadataPackage.ps1') `
    -NupkgPath $nupkgPath -OutputDir $WinmdDir

Push-Location $root
try {
    $dotnet = Resolve-Dotnet
    Invoke-Native $dotnet @(
        'run', '--project', 'exporter/WinmdExporter', '-c', 'Release', '--',
        '--manifest', (Join-Path $WinmdDir 'assemblies.json'),
        '--out', $IrDir
    )
    Invoke-Native 'zig' @(
        'build', 'run', '--',
        '--ir', $IrDir,
        '--out', $LibraryDir,
        '--api-report', (Join-Path $ReportDir 'api.json'),
        '--generation-report', (Join-Path $ReportDir 'generation.json'),
        '--abi-manifest', (Join-Path $ReportDir 'abi-manifest.json')
    )
} finally {
    Pop-Location
}

if (-not $SkipPackage) {
    & (Join-Path $PSScriptRoot 'New-ZigPackage.ps1') `
        -LibraryDir $LibraryDir -OutputDir $PackageDir `
        -Name 'win32' -Version $lock.BindingVersion `
        -Fingerprint '0xb50ba1d100000001' -MinimumZigVersion $packageFloor `
        -IrDir $IrDir -LockPath $LockPath
}

Write-Output $PackageDir
