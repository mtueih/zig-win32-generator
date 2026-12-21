#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('zig-pin-test-' + [guid]::NewGuid().ToString('N'))
$testRepo = Join-Path $tempRoot 'repo'
$testTools = Join-Path $testRepo 'tools'
[void][System.IO.Directory]::CreateDirectory($testTools)
$oldPath = $env:PATH

try {
    # Exercise a disposable repo so neither the dry-run nor rollback test can
    # ever modify the user's actual lock.json.
    $testScript = Join-Path $testTools 'Update-ZigPin.ps1'
    Copy-Item -LiteralPath (Join-Path $repoRoot 'tools/Update-ZigPin.ps1') -Destination $testScript
    $testLock = Join-Path $testRepo 'lock.json'
    Copy-Item -LiteralPath (Join-Path $repoRoot 'lock.json') -Destination $testLock

    # Dry-run is an offline planning operation: it must not require the target
    # compiler to be installed and must not mutate the lock file.
    $beforeDry = [System.IO.File]::ReadAllText($testLock)
    $originalFloor = [string](($beforeDry | ConvertFrom-Json).package_minimum_zig_version)
    $dryOutput = & pwsh -NoProfile -File $testScript -ZigVersion '0.18.0' -DryRun 2>&1
    if ($LASTEXITCODE -ne 0) { throw "dry-run failed: $($dryOutput -join "`n")" }
    $proposed = ($dryOutput -join "`n") | ConvertFrom-Json
    if ($proposed.zig_version -cne '0.18.0') { throw 'dry-run did not propose the requested Zig pin' }
    if ([string]$proposed.package_minimum_zig_version -cne $originalFloor) { throw 'dry-run changed the package floor during a compatible upgrade' }
    if ([System.IO.File]::ReadAllText($testLock) -cne $beforeDry) { throw 'dry-run modified the lock file' }

    # Raising the floor is an explicit compatibility decision, not an implicit
    # consequence of moving the anchor to a newer compiler.
    $floorOutput = & pwsh -NoProfile -File $testScript -ZigVersion '0.18.0' -PackageMinimumZigVersion '0.18.0' -DryRun 2>&1
    if ($LASTEXITCODE -ne 0) { throw "explicit floor dry-run failed: $($floorOutput -join "`n")" }
    $floorProposed = ($floorOutput -join "`n") | ConvertFrom-Json
    if ([string]$floorProposed.package_minimum_zig_version -cne '0.18.0') { throw 'explicit floor dry-run did not propose the requested floor' }
    if ([System.IO.File]::ReadAllText($testLock) -cne $beforeDry) { throw 'explicit floor dry-run modified the lock file' }

    # A fake target compiler reports the requested version and then fails the
    # unit step. The helper must restore the exact original bytes.
    $mockDir = Join-Path $tempRoot 'mock-bin'
    [void][System.IO.Directory]::CreateDirectory($mockDir)
    $mockZig = Join-Path $mockDir 'zig.cmd'
    $mockText = @('@echo off', 'if /I "%1"=="version" (echo 0.18.0& exit /b 0)', 'exit /b 1') -join "`r`n"
    [System.IO.File]::WriteAllText($mockZig, $mockText + "`r`n")
    $beforeRollback = [System.IO.File]::ReadAllText($testLock)
    $env:PATH = $mockDir + [System.IO.Path]::PathSeparator + $oldPath
    $rollbackOutput = & pwsh -NoProfile -File $testScript -ZigVersion '0.18.0' 2>&1
    if ($LASTEXITCODE -eq 0) { throw 'update unexpectedly succeeded with a failing mock compiler' }
    if (($rollbackOutput -join "`n") -notmatch 'restored the original lock.json') { throw "helper did not reach rollback path: $($rollbackOutput -join "`n")" }
    if ([System.IO.File]::ReadAllText($testLock) -cne $beforeRollback) { throw 'failed verification did not restore lock.json byte-for-byte' }

    Write-Output 'PASS Zig pin dry-run and rollback'
} finally {
    $env:PATH = $oldPath
    if ([System.IO.Directory]::Exists($tempRoot)) { [System.IO.Directory]::Delete($tempRoot, $true) }
}
