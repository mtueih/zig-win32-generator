#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Reads and validates lock.json.
#>
[CmdletBinding()]
param(
    [string]$Path = (Join-Path (Split-Path -Parent $PSScriptRoot) 'lock.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "lock file not found: $Path"
}

$lock = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json

$required = @(
    'binding_version',
    'zig_version',
    'package_minimum_zig_version',
    'win32metadata_version',
    'win32metadata_nupkg_sha256'
)
foreach ($name in $required) {
    if ([string]::IsNullOrWhiteSpace([string]$lock.$name)) {
        throw "missing $name in $Path"
    }
}

if ([string]$lock.win32metadata_nupkg_sha256 -notmatch '^[0-9A-Fa-f]{64}$') {
    throw "invalid win32metadata_nupkg_sha256 in $Path"
}
if ([string]$lock.binding_version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$') {
    throw "invalid binding_version in $Path"
}

if ([string]$lock.package_minimum_zig_version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$') {
    throw "invalid package_minimum_zig_version in $Path"
}
if ([string]$lock.zig_version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$') {
    throw "invalid zig_version in $Path"
}
$packageFloorText = [string]$lock.package_minimum_zig_version
$anchorText = [string]$lock.zig_version
$packageFloorRelease = ($packageFloorText -split '-')[0]
$anchorRelease = ($anchorText -split '-')[0]
$packageFloorVersion = [version]$packageFloorRelease
$anchorVersion = [version]$anchorRelease
if ($packageFloorVersion -gt $anchorVersion) {
    throw "package_minimum_zig_version in $Path is newer than zig_version"
}

# The .NET SDK used to build WinmdExporter is pinned exactly, like every other
# toolchain input. lock.json does not carry it today, so the default below is the
# pinned value; if a dotnet_sdk_version key is ever added, it is validated and
# preferred here. Read the raw key explicitly: PowerShell property access is
# case-insensitive and would otherwise bind to the DotnetSdkVersion output
# property instead of the JSON key.
$defaultDotnetSdkVersion = '10.0.405'
$rawDotnetSdkVersion = if ($null -ne $lock.PSObject.Properties['dotnet_sdk_version']) {
    [string]$lock.dotnet_sdk_version
} else {
    $null
}
$dotnetSdkVersion = if ([string]::IsNullOrWhiteSpace($rawDotnetSdkVersion)) {
    $defaultDotnetSdkVersion
} else {
    if ($rawDotnetSdkVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') {
        throw "invalid dotnet_sdk_version in $Path"
    }
    $rawDotnetSdkVersion
}

[pscustomobject]@{
    BindingVersion              = [string]$lock.binding_version
    ZigVersion                  = [string]$lock.zig_version
    PackageMinimumZigVersion    = [string]$lock.package_minimum_zig_version
    DotnetSdkVersion             = $dotnetSdkVersion
    Win32metadataVersion        = [string]$lock.win32metadata_version
    Win32metadataNupkgSha256    = ([string]$lock.win32metadata_nupkg_sha256).ToLowerInvariant()
}
