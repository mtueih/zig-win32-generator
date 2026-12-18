#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Compares two generated API reports and classifies the difference.

A change is safe only when no existing declaration is removed or changed.
New declarations are additive; changes to existing type shapes, signatures,
constant values, or architecture masks require manual review.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Before,
    [Parameter(Mandatory = $true)][string]$After
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-Api {
    param([Parameter(Mandatory = $true)][string]$Path)
    $json = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($null -eq $json.declarations) { throw "missing declarations in $Path" }
    $map = @{}
    foreach ($decl in $json.declarations) {
        $id = [string]$decl.id
        if ([string]::IsNullOrWhiteSpace($id)) { throw "missing declaration id in $Path" }
        if ($map.ContainsKey($id)) { throw "duplicate declaration id '$id' in $Path" }
        $map[$id] = [pscustomobject]@{
            kind      = [string]$decl.kind
            namespace = [string]$decl.namespace
            name      = [string]$decl.name
            signature = [string]$decl.signature
            arch      = [string]$decl.arch
        }
    }
    return $map
}

$beforeMap = Read-Api $Before
$afterMap = Read-Api $After

$added = @()
$removed = @()
$changed = @()

foreach ($id in $beforeMap.Keys) {
    if (-not $afterMap.ContainsKey($id)) { $removed += $id }
}
foreach ($id in $afterMap.Keys) {
    if (-not $beforeMap.ContainsKey($id)) {
        $added += $id
        continue
    }
    $a = $beforeMap[$id]
    $b = $afterMap[$id]
    if ($a.kind -ne $b.kind -or $a.namespace -ne $b.namespace -or
        $a.name -ne $b.name -or $a.signature -ne $b.signature -or $a.arch -ne $b.arch) {
        $changed += $id
    }
}

$added = @($added | Sort-Object)
$removed = @($removed | Sort-Object)
$changed = @($changed | Sort-Object)

$result = [ordered]@{
    safeAdditive = ($removed.Count -eq 0 -and $changed.Count -eq 0)
    added        = $added
    removed      = $removed
    changed      = $changed
}
Write-Output ($result | ConvertTo-Json -Depth 5)
