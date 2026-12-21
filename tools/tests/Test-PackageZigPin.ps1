#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$packageDir = Join-Path $repoRoot 'zig-out/package'
$zonPath = Join-Path $packageDir 'build.zig.zon'

if (-not (Test-Path -LiteralPath $packageDir -PathType Container)) {
    [Console]::Error.WriteLine("generated package not found: $packageDir")
    exit 1
}
if (-not (Test-Path -LiteralPath $zonPath -PathType Leaf)) {
    [Console]::Error.WriteLine("package manifest not found: $zonPath")
    exit 1
}

$lock = & (Join-Path $repoRoot 'tools/Get-Lock.ps1')
$lockedVersion = [string]$lock.ZigVersion
$lockedFloor = [string]$lock.PackageMinimumZigVersion

$zonText = Get-Content -LiteralPath $zonPath -Raw

$matches = [regex]::Matches($zonText, '(?m)^\s*\.minimum_zig_version\s*=\s*"([^"]+)"')
if ($matches.Count -ne 1) {
    [Console]::Error.WriteLine("expected exactly one .minimum_zig_version in $zonPath, found $($matches.Count)")
    exit 1
}
$declaredVersion = $matches[0].Groups[1].Value

$manifestPath = Join-Path $packageDir 'win32-manifest.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$manifestAnchor = [string]$manifest.zigVersion
$lockedFloorRelease = ($lockedFloor -split '-')[0]
$lockedAnchorRelease = ($lockedVersion -split '-')[0]
$declaredRelease = ($declaredVersion -split '-')[0]

# The package declares a compatibility floor, not the anchor. The floor must
# equal the locked floor and cannot exceed the anchor; the manifest must still
# record the anchor as provenance.
if ([version]$lockedFloorRelease -gt [version]$lockedAnchorRelease) {
    [Console]::Error.WriteLine("lock.json package floor '$lockedFloor' is newer than the anchor '$lockedVersion'")
    exit 1
}
if ($declaredVersion -cne $lockedFloor) {
    [Console]::Error.WriteLine("package .minimum_zig_version '$declaredVersion' does not match the locked package floor '$lockedFloor'")
    exit 1
}
if ([version]$declaredRelease -gt [version]$lockedAnchorRelease) {
    [Console]::Error.WriteLine("package .minimum_zig_version '$declaredVersion' is newer than the locked anchor '$lockedVersion'")
    exit 1
}
if ($manifestAnchor -cne $lockedVersion) {
    [Console]::Error.WriteLine("package manifest zigVersion '$manifestAnchor' does not record the locked anchor '$lockedVersion'")
    exit 1
}

Write-Output "package Zig policy OK: floor $declaredVersion (<= anchor $lockedVersion), anchor recorded in manifest"
exit 0
