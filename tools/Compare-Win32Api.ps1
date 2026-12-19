#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Compares two generated API reports and classifies the difference.

A change is safe only for a known report schema whose additions have complete
architecture-specific ABI details and whose existing declarations are unchanged.
This classification is advisory: it never authorizes an automatic merge.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Before,
    [Parameter(Mandatory = $true)][string]$After
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$knownKinds = @('alias', 'com', 'constant', 'delegate', 'enum', 'function', 'handle', 'record')
$reviewReasons = [System.Collections.Generic.List[string]]::new()

function Test-AbiSignature {
    param([string]$Kind, [string]$Signature)
    if ([string]::IsNullOrWhiteSpace($Signature)) { return $false }
    switch ($Kind) {
        'record' { return $Signature -match '(?:^|[;{,])layout=(?:sequential|explicit)(?:[;,}]|$)' -and
            $Signature -match '(?:^|[;{,])pack=(?:default|[0-9]+)(?:[;,}]|$)' -and
            $Signature -match '(?:^|[;{,])union=(?:true|false)(?:[;,}]|$)' }
        { $_ -in @('function', 'delegate', 'com') } {
            return $Signature -match '(?:^|[;{,])callconv=[^;,{}]+(?:[;,}]|$)' -and
                $Signature -match '(?:^|[;{,])projected=[^;,{}]+(?:[;,}]|$)'
        }
        default { return $true }
    }
}

function Read-Api {
    param([Parameter(Mandatory = $true)][string]$Path)
    $json = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $schemaProperty = $json.PSObject.Properties['schemaVersion']
    if ($null -eq $schemaProperty -or $schemaProperty.Value -isnot [ValueType] -or [int]$schemaProperty.Value -ne 2) {
        [void]$reviewReasons.Add("unsupported API report schema in $Path")
    }
    if ($null -eq $json.declarations) { throw "missing declarations in $Path" }
    $map = @{}
    foreach ($decl in $json.declarations) {
        $id = [string]$decl.id
        if ([string]::IsNullOrWhiteSpace($id)) { throw "missing declaration id in $Path" }
        if ($map.ContainsKey($id)) { throw "duplicate declaration id '$id' in $Path" }
        $kind = [string]$decl.kind
        $signature = [string]$decl.signature
        $arch = [string]$decl.arch
        if ($kind -notin $knownKinds) { [void]$reviewReasons.Add("unknown declaration kind '$kind' for '$id' in $Path") }
        if ($arch -notmatch '^[1-7]$') { [void]$reviewReasons.Add("invalid architecture mask '$arch' for '$id' in $Path") }
        # The aggregate signature is a deterministic variants summary. Validate
        # complete ABI information on each variant, not on that summary.
        if ([string]::IsNullOrWhiteSpace($signature)) { [void]$reviewReasons.Add("missing aggregate signature for '$id' in $Path") }
        $variantsProperty = $decl.PSObject.Properties['variants']
        $variants = @()
        $variantMask = 0
        $previousArch = 0
        if ($null -eq $variantsProperty -or $null -eq $variantsProperty.Value -or @($variantsProperty.Value).Count -eq 0) {
            [void]$reviewReasons.Add("missing architecture variants for '$id' in $Path")
        } else {
            $seenArches = @{}
            foreach ($variant in @($variantsProperty.Value)) {
                $variantArch = [string]$variant.arch
                $variantSignature = [string]$variant.signature
                if ($variantArch -notmatch '^[1-7]$' -or $seenArches.ContainsKey($variantArch)) {
                    [void]$reviewReasons.Add("invalid or duplicate architecture variant '$variantArch' for '$id' in $Path")
                    continue
                }
                if ([int]$variantArch -lt $previousArch) {
                    [void]$reviewReasons.Add("architecture variants are not sorted for '$id' in $Path")
                }
                $previousArch = [int]$variantArch
                $seenArches[$variantArch] = $true
                $variantMask = $variantMask -bor [int]$variantArch
                if (-not (Test-AbiSignature -Kind $kind -Signature $variantSignature)) {
                    [void]$reviewReasons.Add("missing variant ABI details for '$id' architecture '$variantArch' in $Path")
                }
                $variants += [pscustomobject]@{ arch = $variantArch; signature = $variantSignature }
            }
        }
        if ($arch -match '^[1-7]$' -and $variantMask -ne [int]$arch) {
            [void]$reviewReasons.Add("architecture variants do not cover mask '$arch' for '$id' in $Path")
        }
        $map[$id] = [pscustomobject]@{
            kind      = [string]$decl.kind
            namespace = [string]$decl.namespace
            name      = [string]$decl.name
            signature = $signature
            arch      = $arch
            variants  = $variants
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
    $aVariants = @($a.variants | ForEach-Object { "$($_.arch):$($_.signature)" }) -join '|'
    $bVariants = @($b.variants | ForEach-Object { "$($_.arch):$($_.signature)" }) -join '|'
    if ($a.kind -ne $b.kind -or $a.namespace -ne $b.namespace -or
        $a.name -ne $b.name -or $a.signature -ne $b.signature -or $a.arch -ne $b.arch -or
        $aVariants -cne $bVariants) {
        $changed += $id
    }
}

$added = @($added | Sort-Object)
$removed = @($removed | Sort-Object)
$changed = @($changed | Sort-Object)

$result = [ordered]@{
    safeAdditive = ($removed.Count -eq 0 -and $changed.Count -eq 0 -and $reviewReasons.Count -eq 0)
    added        = $added
    removed      = $removed
    changed      = $changed
    reviewReasons = @($reviewReasons | Sort-Object -Unique)
}
Write-Output ($result | ConvertTo-Json -Depth 5)
