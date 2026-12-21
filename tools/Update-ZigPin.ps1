#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Updates the Zig compiler pin after running verification.

.DESCRIPTION
The requested Zig compiler must already be installed and selected as `zig`.
The script temporarily updates lock.json, runs unit and quick verification,
and restores the original file if either step fails. It never pushes, commits,
or publishes a package.

.PARAMETER ZigVersion
Exact Zig version to pin, for example 0.18.0.

.PARAMETER PackageMinimumZigVersion
Optional compatibility floor for the generated package. It defaults to the
current floor, so a compatible compiler upgrade does not raise it implicitly.

.PARAMETER DryRun
Print the proposed lock file without changing files or running verification.

.EXAMPLE
pwsh -NoProfile -File tools/Update-ZigPin.ps1 -ZigVersion 0.18.0
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ZigVersion,
    [string]$PackageMinimumZigVersion,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$RepoRoot = Split-Path -Parent $PSScriptRoot
$LockPath = Join-Path $RepoRoot 'lock.json'
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

if ($ZigVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$') {
    throw "invalid Zig version: $ZigVersion (expected an exact semantic version)"
}
if (-not (Test-Path -LiteralPath $LockPath -PathType Leaf)) {
    throw "lock file not found: $LockPath"
}

$originalText = [System.IO.File]::ReadAllText($LockPath)
$lock = $originalText | ConvertFrom-Json
$oldVersion = [string]$lock.zig_version
$oldFloor = [string]$lock.package_minimum_zig_version
if ([string]::IsNullOrWhiteSpace($oldFloor)) {
    throw 'lock.json is missing package_minimum_zig_version'
}
$newFloor = if ([string]::IsNullOrWhiteSpace($PackageMinimumZigVersion)) {
    $oldFloor
} else {
    $PackageMinimumZigVersion
}
if ($newFloor -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$') {
    throw "invalid package minimum Zig version: $newFloor"
}
$newFloorRelease = ($newFloor -split '-')[0]
$newAnchorRelease = ($ZigVersion -split '-')[0]
if ([version]$newFloorRelease -gt [version]$newAnchorRelease) {
    throw "package floor '$newFloor' would be newer than the requested anchor '$ZigVersion'"
}
if ($oldVersion -ceq $ZigVersion -and $newFloor -ceq $oldFloor) {
    Write-Output "lock.json already pins Zig $ZigVersion"
    exit 0
}

$lock.zig_version = $ZigVersion
$lock.package_minimum_zig_version = $newFloor
$updatedText = ($lock | ConvertTo-Json -Depth 10) + "`n"
if ($DryRun) {
    Write-Output $updatedText
    exit 0
}

$installedVersion = (& zig version 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { throw 'could not query the installed Zig compiler' }
if ($installedVersion -cne $ZigVersion) {
    throw "installed Zig is $installedVersion, but requested pin is $ZigVersion; install/select the requested compiler first"
}

$updated = $false
try {
    [System.IO.File]::WriteAllText($LockPath, $updatedText, $Utf8NoBom)
    $updated = $true

    Push-Location $RepoRoot
    try {
        Write-Output "Running zig build unit with Zig $ZigVersion"
        & zig build unit
        if ($LASTEXITCODE -ne 0) { throw "unit tests failed (exit $LASTEXITCODE)" }

        Write-Output 'Running quick pipeline, ABI and runtime verification'
        & pwsh -NoProfile -File (Join-Path $RepoRoot 'tools/Invoke-Tests.ps1') -Quick
        if ($LASTEXITCODE -ne 0) { throw "quick verification failed (exit $LASTEXITCODE)" }
    } finally {
        Pop-Location
    }

    $floorNote = if ($newFloor -ceq $oldFloor) { "package floor unchanged at $newFloor" } else { "package floor changed $oldFloor -> $newFloor" }
    Write-Output "Zig pin updated: $oldVersion -> $ZigVersion; $floorNote"
} catch {
    if ($updated) {
        [System.IO.File]::WriteAllText($LockPath, $originalText, $Utf8NoBom)
        Write-Warning 'Verification failed; restored the original lock.json.'
    }
    throw
}
