#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Runs the self-contained generator verification suite.

.PARAMETER Quick
Skips the all-namespace compile check.

.PARAMETER Determinism
Generates a second library tree from the same IR and compares every file.
#>
[CmdletBinding()]
param(
    [switch]$Quick,
    [switch]$Determinism
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$packageDir = Join-Path $root 'zig-out/package'
$libraryDir = Join-Path $root 'zig-out/library'
$irDir = Join-Path $root 'zig-out/ir'

function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments, [string]$WorkingDirectory = $root)
    Push-Location $WorkingDirectory
    try {
        & $Exe @Arguments
        if ($LASTEXITCODE -ne 0) {
            throw "$Exe failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
    }
}

function Compare-LibraryTrees {
    param([string]$A, [string]$B)
    function Read-Tree {
        param([string]$Base)
        $map = @{}
        foreach ($file in Get-ChildItem -LiteralPath $Base -Recurse -File) {
            $rel = $file.FullName.Substring($Base.Length + 1).Replace('\', '/')
            if ([IO.Path]::GetFileName($rel).StartsWith('_') -or $rel.EndsWith('.pdb')) { continue }
            $map[$rel] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
        return $map
    }
    $fa = Read-Tree $A
    $fb = Read-Tree $B
    $keys = @($fa.Keys) + @($fb.Keys) | Sort-Object -Unique
    $bad = @()
    foreach ($key in $keys) {
        if (-not $fa.ContainsKey($key) -or -not $fb.ContainsKey($key) -or $fa[$key] -ne $fb[$key]) {
            $bad += $key
        }
    }
    if ($bad.Count -gt 0) {
        throw "non-deterministic output: $($bad[0..([Math]::Min(19, $bad.Count - 1))] -join ', ')"
    }
    Write-Output "determinism OK: $($fa.Count) files identical"
}

& (Join-Path $PSScriptRoot 'Invoke-Win32Pipeline.ps1') | Out-Null

if ($Determinism) {
    $other = Join-Path $root '_regen/library'
    if (Test-Path -LiteralPath $other) { Remove-Item -LiteralPath $other -Recurse -Force }
    try {
        Invoke-Native 'zig' @(
            'build', 'run', '--',
            '--ir', $irDir,
            '--out', $other,
            '--api-report', (Join-Path $root '_regen/api.json'),
            '--generation-report', (Join-Path $root '_regen/generation.json')
        )
        Compare-LibraryTrees -A $libraryDir -B $other
    } finally {
        if (Test-Path -LiteralPath (Join-Path $root '_regen')) {
            Remove-Item -LiteralPath (Join-Path $root '_regen') -Recurse -Force
        }
    }
}

if (-not $Quick) {
    & (Join-Path $PSScriptRoot 'Test-AllNamespaces.ps1') -BindingsDir $packageDir -Jobs 6
    if ($LASTEXITCODE -ne 0) { throw 'all-namespace compile check failed' }
}

& (Join-Path $PSScriptRoot 'Test-Abi.ps1') -BindingsDir (Join-Path $packageDir 'src')
if ($LASTEXITCODE -ne 0) { throw 'ABI check failed' }

$runtimeDir = Join-Path $packageDir 'src'
$dst = Join-Path $runtimeDir '_runtime_test.zig'
$exe = Join-Path $runtimeDir '_runtime_test.exe'
Copy-Item -LiteralPath (Join-Path $root 'test/runtime_test.zig') -Destination $dst -Force
try {
    Invoke-Native 'zig' @(
        'build-exe', '-target', 'x86_64-windows-gnu',
        "-femit-bin=$exe", '_runtime_test.zig'
    ) -WorkingDirectory $runtimeDir
    & $exe
    if ($LASTEXITCODE -ne 0) { throw 'runtime smoke test failed' }
} finally {
    foreach ($path in @($dst, $exe, "$exe.pdb")) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Write-Output 'all checks passed'
