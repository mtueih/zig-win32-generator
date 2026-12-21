#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Runs the self-contained generator verification suite.

.PARAMETER Quick
Skips the all-namespace compile check.

.PARAMETER Determinism
Generates second library and package trees from the same IR and compares every file.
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

function Compare-PackageTrees {
    param([string]$A, [string]$B)
    function Read-PackageTree {
        param([string]$Base)
        $map = @{}
        foreach ($file in Get-ChildItem -LiteralPath $Base -Recurse -File -Force) {
            $rel = [System.IO.Path]::GetRelativePath($Base, $file.FullName).Replace('\', '/')
            $map[$rel] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
        return $map
    }
    $fa = Read-PackageTree $A
    $fb = Read-PackageTree $B
    $keys = @($fa.Keys) + @($fb.Keys) | Sort-Object -Unique
    $bad = @()
    foreach ($key in $keys) {
        if (-not $fa.ContainsKey($key) -or -not $fb.ContainsKey($key) -or $fa[$key] -ne $fb[$key]) { $bad += $key }
    }
    if ($bad.Count -gt 0) {
        throw "non-deterministic package output: $($bad[0..([Math]::Min(19, $bad.Count - 1))] -join ', ')"
    }
    Write-Output "package determinism OK: $($fa.Count) files identical"
}

function Get-PackageSnapshot {
    param([string]$Base)
    $snapshot = @{}
    $basePath = [System.IO.Path]::GetFullPath($Base)
    foreach ($directory in [System.IO.Directory]::EnumerateDirectories($basePath, '*', [System.IO.SearchOption]::AllDirectories)) {
        $relative = [System.IO.Path]::GetRelativePath($basePath, $directory).Replace('\', '/')
        $snapshot["d:$relative"] = 'directory'
    }
    foreach ($file in [System.IO.Directory]::EnumerateFiles($basePath, '*', [System.IO.SearchOption]::AllDirectories)) {
        $relative = [System.IO.Path]::GetRelativePath($basePath, $file).Replace('\', '/')
        $snapshot["f:$relative"] = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    }
    return $snapshot
}

function Copy-PackageForVerification {
    param([string]$Source, [string]$Destination)
    $excludedDirectoryNames = @('.zig-cache', '.cache', 'b', 'h', 'o', 'tmp', 'z')
    $excludedExtensions = @('.exe', '.pdb', '.obj', '.o', '.tmp')
    [void][System.IO.Directory]::CreateDirectory($Destination)
    $sourcePrefix = [System.IO.Path]::GetFullPath($Source).TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
    foreach ($directory in [System.IO.Directory]::EnumerateDirectories($Source, '*', [System.IO.SearchOption]::AllDirectories)) {
        $relative = $directory.Substring($sourcePrefix.Length)
        $segments = $relative -split '[\\/]'
        if (@($segments | Where-Object { $_ -in $excludedDirectoryNames }).Count -gt 0) { continue }
        [void][System.IO.Directory]::CreateDirectory((Join-Path $Destination $relative))
    }
    foreach ($file in [System.IO.Directory]::EnumerateFiles($Source, '*', [System.IO.SearchOption]::AllDirectories)) {
        $relative = $file.Substring($sourcePrefix.Length)
        $segments = $relative -split '[\\/]'
        $leaf = [System.IO.Path]::GetFileName($file)
        if (@($segments | Where-Object { $_ -in $excludedDirectoryNames }).Count -gt 0 -or
            $leaf -match '^_runtime_test\.' -or [System.IO.Path]::GetExtension($file) -in $excludedExtensions -or
            $leaf -match '\.(?:tmp|temp)$') { continue }
        $destinationFile = Join-Path $Destination $relative
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($destinationFile))
        [System.IO.File]::Copy($file, $destinationFile, $false)
    }
}

# The generator's source-level Zig tests are part of every verification tier.
# Running them before the full pipeline keeps regressions in the IR loader,
# layout model, and overrides visible without depending on generated output.
Invoke-Native 'zig' @('build', 'unit')

& (Join-Path $PSScriptRoot 'Invoke-Win32Pipeline.ps1') | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'win32 pipeline failed' }

if ($Determinism) {
    $other = Join-Path $root '_regen/library'
    $otherPackage = Join-Path $root '_regen/package'
    if (Test-Path -LiteralPath (Join-Path $root '_regen')) { Remove-Item -LiteralPath (Join-Path $root '_regen') -Recurse -Force }
    try {
        Invoke-Native 'zig' @(
            'build', 'run', '--',
            '--ir', $irDir,
            '--out', $other,
            '--api-report', (Join-Path $root '_regen/api.json'),
            '--generation-report', (Join-Path $root '_regen/generation.json')
        )
        Compare-LibraryTrees -A $libraryDir -B $other
        $lock = & (Join-Path $PSScriptRoot 'Get-Lock.ps1')
        & (Join-Path $PSScriptRoot 'New-ZigPackage.ps1') `
            -LibraryDir $other -OutputDir $otherPackage -Name 'win32' `
            -Version $lock.BindingVersion -Fingerprint '0xb50ba1d100000001' `
            -MinimumZigVersion $lock.PackageMinimumZigVersion -IrDir $irDir
        & (Join-Path $PSScriptRoot 'Test-PackageHygiene.ps1') -PackageDir $otherPackage | Out-Null
        Compare-PackageTrees -A $packageDir -B $otherPackage
    } finally {
        if (Test-Path -LiteralPath (Join-Path $root '_regen')) {
            Remove-Item -LiteralPath (Join-Path $root '_regen') -Recurse -Force
        }
    }
}

$null = & (Join-Path $PSScriptRoot 'Test-PackageHygiene.ps1') -PackageDir $packageDir
$packageSnapshot = Get-PackageSnapshot -Base $packageDir
$verifyRoot = Join-Path $root 'zig-out/_verify'
$verifyPackage = Join-Path $verifyRoot ('package-' + [guid]::NewGuid().ToString('N'))
try {
    [void][System.IO.Directory]::CreateDirectory($verifyRoot)
    Copy-PackageForVerification -Source $packageDir -Destination $verifyPackage
    if (-not $Quick) {
        & (Join-Path $PSScriptRoot 'Test-AllNamespaces.ps1') -BindingsDir $verifyPackage -Jobs 6
        if ($LASTEXITCODE -ne 0) { throw 'all-namespace compile check failed' }
    }

    & (Join-Path $PSScriptRoot 'Test-Abi.ps1') -BindingsDir $verifyPackage
    if ($LASTEXITCODE -ne 0) { throw 'ABI check failed' }

    # The exhaustive ABI check compares every generated record against the SDK
    # headers, not just the curated sample. It needs the manifest the pipeline
    # wrote, and it uses the same header set as the curated check, so the two
    # agree on what the SDK declares.
    & (Join-Path $PSScriptRoot 'Test-AbiExhaustive.ps1') `
        -ManifestPath (Join-Path $root 'zig-out/reports/abi-manifest.json') `
        -ReportPath (Join-Path $root 'zig-out/reports/abi-exhaustive.json')
    if ($LASTEXITCODE -ne 0) { throw 'exhaustive ABI check failed' }

    # The signature check compares every exported function's parameter types
    # with the SDK's own prototypes, on the properties the ABI depends on:
    # the size and the alignment of every parameter.
    & (Join-Path $PSScriptRoot 'Test-AbiSignatures.ps1') `
        -ManifestPath (Join-Path $root 'zig-out/reports/abi-manifest.json') `
        -ReportPath (Join-Path $root 'zig-out/reports/abi-signatures.json')
    if ($LASTEXITCODE -ne 0) { throw 'ABI signature check failed' }

    # The example is the consumer's view of the package: it imports the
    # bindings by name, exactly as a dependent project does. Building it here
    # keeps the package's public shape working, not just its internals.
    # The cache and the build root are kept inside examples/ so that building
    # the example never leaves build residue in the repository.
    $savedGlobalCache = [Environment]::GetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', 'Process')
    $savedLocalCache = [Environment]::GetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', 'Process')
    [Environment]::SetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', (Join-Path $root 'examples/.zig-global'), 'Process')
    [Environment]::SetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', (Join-Path $root 'examples/.zig-cache'), 'Process')
    try {
    Invoke-Native 'zig' @(
        'build', '--build-file', (Join-Path $root 'examples/build.zig'),
        'example', "-Dpackage-dir=$verifyPackage"
    ) -WorkingDirectory (Join-Path $root 'examples')
    } finally {
        [Environment]::SetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', $savedGlobalCache, 'Process')
        [Environment]::SetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', $savedLocalCache, 'Process')
    }
    if ($LASTEXITCODE -ne 0) { throw 'example consumer build failed' }

    $runtimeDir = Join-Path $verifyPackage 'src'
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
} finally {
    if (Test-Path -LiteralPath $verifyPackage) { Remove-Item -LiteralPath $verifyPackage -Recurse -Force }
    # `Test-Path` takes `-PathType` and the path, so the emptiness test has to
    # be a separate condition. Combining them with `-and` made PowerShell read
    # `and` as a parameter name, and the script failed in its cleanup block
    # after every successful run.
    if ((Test-Path -LiteralPath $verifyRoot -PathType Container) -and
        @(Get-ChildItem -LiteralPath $verifyRoot -Force).Count -eq 0) {
        Remove-Item -LiteralPath $verifyRoot -Force
    }
    $packageAfter = Get-PackageSnapshot -Base $packageDir
    $snapshotKeys = @($packageSnapshot.Keys) + @($packageAfter.Keys) | Sort-Object -Unique
    foreach ($key in $snapshotKeys) {
        if (-not $packageSnapshot.ContainsKey($key) -or -not $packageAfter.ContainsKey($key) -or $packageSnapshot[$key] -ne $packageAfter[$key]) {
            throw "verification modified packaged output: $key"
        }
    }
}
Write-Output 'all checks passed'
