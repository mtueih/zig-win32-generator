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

$zonText = Get-Content -LiteralPath $zonPath -Raw

$matches = [regex]::Matches($zonText, '(?m)^\s*\.minimum_zig_version\s*=\s*"([^"]+)"')
if ($matches.Count -ne 1) {
    [Console]::Error.WriteLine("expected exactly one .minimum_zig_version in $zonPath, found $($matches.Count)")
    exit 1
}
$declaredVersion = $matches[0].Groups[1].Value

# The generator requires the exact pinned Zig version (build.zig panics unless
# builtin.zig_version equals the locked version exactly), but the package only
# declares .minimum_zig_version, which reads as "at least this version". The
# package therefore under-constrains what actually works. This check fails the
# build whenever the declared value is not exactly the locked Zig version, so a
# mismatch can never pass silently.
if ($declaredVersion -cne $lockedVersion) {
    [Console]::Error.WriteLine("package .minimum_zig_version '$declaredVersion' does not exactly match the locked zig_version '$lockedVersion'")
    exit 1
}

Write-Output "package Zig pin OK: .minimum_zig_version == $lockedVersion"
exit 0