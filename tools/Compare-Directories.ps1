#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Compares two directory trees by relative path and SHA-256.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Left,
    [Parameter(Mandatory = $true)][string]$Right
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-Tree {
    param([Parameter(Mandatory = $true)][string]$Base)
    if (-not (Test-Path -LiteralPath $Base -PathType Container)) { throw "missing directory: $Base" }
    $map = @{}
    foreach ($file in Get-ChildItem -LiteralPath $Base -Recurse -File) {
        $rel = $file.FullName.Substring($Base.Length + 1).Replace('\', '/')
        $map[$rel] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    return $map
}

$leftMap = Read-Tree $Left
$rightMap = Read-Tree $Right
$keys = @($leftMap.Keys) + @($rightMap.Keys) | Sort-Object -Unique
$differences = @()
foreach ($key in $keys) {
    if (-not $leftMap.ContainsKey($key) -or -not $rightMap.ContainsKey($key) -or
        $leftMap[$key] -ne $rightMap[$key]) {
        $differences += $key
    }
}

$result = [ordered]@{
    identical = ($differences.Count -eq 0)
    files     = $leftMap.Count
    differences = @($differences | Sort-Object)
}
Write-Output ($result | ConvertTo-Json -Depth 5)
if ($differences.Count -gt 0) { exit 2 }
