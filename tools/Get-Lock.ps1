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
    'zig_version',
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

[pscustomobject]@{
    ZigVersion                  = [string]$lock.zig_version
    Win32metadataVersion        = [string]$lock.win32metadata_version
    Win32metadataNupkgSha256    = ([string]$lock.win32metadata_nupkg_sha256).ToLowerInvariant()
}
