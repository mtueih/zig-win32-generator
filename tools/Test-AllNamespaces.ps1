#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Compile-checks every generated namespace module (semantic analysis only, no link).

.DESCRIPTION
Each namespace file imports sibling/parent modules, which Zig only allows inside the
module root directory. A tiny root wrapper is generated per module at the bindings root:

    test { _ = @import("win32/<...>.zig"); }

The namespace file's own generated test block references all of its pub declarations,
which forces semantic analysis of the whole namespace.

-BindingsDir may point to a package root containing src/win32 (for example
zig-out/package), to that src directory itself, or to a legacy output root containing
win32 (for example zig-out/win32). Relative paths are resolved from the repository root.
Wrappers are removed when the run finishes; failure details are written under the
bindings root as _check_failures_<target>.txt.

.PARAMETER BindingsDir
Bindings/package directory to check. Defaults to <repo>/zig-out/package.

.PARAMETER Jobs
Maximum number of concurrent Zig invocations. Defaults to max(2, ProcessorCount / 2).

.PARAMETER Targets
Zig targets to check. Defaults to $env:WIN32ZIG_TARGETS (comma separated), or
x86-windows-gnu,x86_64-windows-gnu,aarch64-windows-gnu when unset.

.EXAMPLE
pwsh -NoProfile -File tools/Test-AllNamespaces.ps1 -BindingsDir zig-out/win32 -Targets x86_64-windows-gnu -Jobs 4

.PARAMETER ReportPath
Optional JSON summary. The existing text output and failure-detail files remain
unchanged; the report records the exact target list and semantic-only scope.
#>
#requires -Version 7.0
[CmdletBinding()]
param(
    [string]$BindingsDir,
    [int]$Jobs = 0,
    [string[]]$Targets,
    [string]$ReportPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$RepoRoot = Split-Path -Parent $PSScriptRoot
$DefaultTargets = @('x86-windows-gnu', 'x86_64-windows-gnu', 'aarch64-windows-gnu')
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

if ([string]::IsNullOrWhiteSpace($BindingsDir)) {
    $BindingsDir = Join-Path $RepoRoot 'zig-out/package'
}
if (-not [System.IO.Path]::IsPathRooted($BindingsDir)) {
    $BindingsDir = Join-Path $RepoRoot $BindingsDir
}
$BindingsDir = [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath($BindingsDir))
if (-not (Test-Path -LiteralPath $BindingsDir -PathType Container)) {
    throw "bindings directory not found: $BindingsDir"
}

# Prefer the package layout (<BindingsDir>/src/win32), then the legacy layout
# (<BindingsDir>/win32), then a direct path to an inner win32 namespace directory.
$bindingsRoot = $null
$win32Dir = $null
$packageSrc = Join-Path $BindingsDir 'src'
if (Test-Path -LiteralPath (Join-Path $packageSrc 'win32') -PathType Container) {
    $bindingsRoot = $packageSrc
    $win32Dir = Join-Path $packageSrc 'win32'
} elseif (Test-Path -LiteralPath (Join-Path $BindingsDir 'win32') -PathType Container) {
    $bindingsRoot = $BindingsDir
    $win32Dir = Join-Path $BindingsDir 'win32'
} else {
    $leaf = Split-Path -Leaf $BindingsDir
    $parent = Split-Path -Parent $BindingsDir
    if ($leaf -ieq 'win32' -and -not [string]::IsNullOrEmpty($parent)) {
        $parentWin32 = [System.IO.Path]::GetFullPath((Join-Path $parent 'win32'))
        $hasRootSource =
            (Test-Path -LiteralPath (Join-Path $parent 'root.zig') -PathType Leaf) -or
            (Test-Path -LiteralPath (Join-Path $parent 'win32.zig') -PathType Leaf)
        if ($hasRootSource -and [string]::Equals($parentWin32, $BindingsDir, [System.StringComparison]::OrdinalIgnoreCase)) {
            $bindingsRoot = $parent
            $win32Dir = $BindingsDir
        }
    }
}
if ($null -eq $win32Dir) {
    throw "cannot find generated bindings under '$BindingsDir' (expected 'src/win32' or 'win32')"
}

if ($PSBoundParameters.ContainsKey('Targets')) {
    $rawTargets = @($Targets)
} else {
    $envTargets = [Environment]::GetEnvironmentVariable('WIN32ZIG_TARGETS', 'Process')
    if ([string]::IsNullOrWhiteSpace($envTargets)) {
        $rawTargets = $DefaultTargets
    } else {
        $rawTargets = @($envTargets)
    }
}
$targetList = [System.Collections.Generic.List[string]]::new()
$seenTargets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($raw in $rawTargets) {
    foreach ($piece in ([string]$raw -split ',')) {
        $target = $piece.Trim()
        if ($target.Length -gt 0 -and $seenTargets.Add($target)) {
            $targetList.Add($target)
        }
    }
}
if ($targetList.Count -eq 0) {
    throw 'no Zig targets specified (use -Targets or WIN32ZIG_TARGETS)'
}

if ($Jobs -eq 0) {
    $Jobs = [Math]::Max(2, [int]([Environment]::ProcessorCount / 2))
}
if ($Jobs -lt 1) {
    throw "-Jobs must be a positive integer (got $Jobs)"
}

$Zig = [Environment]::GetEnvironmentVariable('ZIG', 'Process')
if ([string]::IsNullOrWhiteSpace($Zig)) {
    $Zig = 'zig'
}
$DefaultGlobalCache = Join-Path (Split-Path -Parent $RepoRoot) '.zig-global'
$DefaultLocalCache = Join-Path $RepoRoot '.zig-cache'
$SavedGlobalCache = [Environment]::GetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', 'Process')
$SavedLocalCache = [Environment]::GetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', 'Process')

$files = [System.Collections.Generic.List[object]]::new()
foreach ($file in Get-ChildItem -LiteralPath $win32Dir -Recurse -File -Force) {
    if (-not $file.Name.EndsWith('.zig', [System.StringComparison]::Ordinal)) { continue }
    if ($file.Name -ceq 'zig.zig') { continue }
    $rel = [System.IO.Path]::GetRelativePath($bindingsRoot, $file.FullName).Replace('\', '/')
    $files.Add([pscustomobject]@{ Rel = $rel; Length = [long]$file.Length })
}
# Match the legacy script: lexicographic first, then a stable sort by file size.
$sortedFiles = @($files | Sort-Object -Property Length, Rel)
if ($sortedFiles.Count -eq 0) {
    throw "no generated namespace .zig files found under '$win32Dir'"
}

$jobsList = [System.Collections.Generic.List[object]]::new()
$wrapperPaths = [System.Collections.Generic.List[string]]::new()
$usedRootNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($target in $targetList) {
    $safeTarget = $target.Replace('-', '_')
    foreach ($file in $sortedFiles) {
        $baseRootName = '_check_' + $safeTarget + '_' + $file.Rel.Replace('/', '_').Replace('.zig', '') + '.zig'
        # Flattening a relative path with underscores can collide (a_b.zig vs a/b.zig);
        # keep the legacy name unless it is already taken, then disambiguate.
        $rootName = $baseRootName
        $suffix = 2
        while (-not $usedRootNames.Add($rootName)) {
            $rootName = $baseRootName.Substring(0, $baseRootName.Length - 4) + '_' + $suffix + '.zig'
            $suffix++
        }
        $wrapperPath = Join-Path $bindingsRoot $rootName
        $wrapperPaths.Add($wrapperPath)
        $jobsList.Add([pscustomobject]@{
                Target      = $target
                Rel         = $file.Rel
                RootName    = $rootName
                WrapperPath = $wrapperPath
                WrapperText = 'test { _ = @import("' + $file.Rel + '"); }' + "`n"
            })
    }
}

$total = $jobsList.Count
$done = 0
$failures = [System.Collections.Generic.List[object]]::new()
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$exitCode = 0
$zigVersion = 'unknown'
try { $zigVersion = ((& $Zig version 2>&1) | ForEach-Object { $_.ToString() }) -join ' ' } catch { }

try {
    if ([string]::IsNullOrEmpty($SavedGlobalCache)) {
        [Environment]::SetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', $DefaultGlobalCache, 'Process')
    }
    if ([string]::IsNullOrEmpty($SavedLocalCache)) {
        [Environment]::SetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', $DefaultLocalCache, 'Process')
    }

    $jobsList | ForEach-Object -Parallel {
        $job = $_
        $zig = $using:Zig
        $root = $using:bindingsRoot
        $wrapperPath = $job.WrapperPath
        $wrapperWritten = $false
        $exit = 1
        $lines = @()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $ErrorActionPreference = 'Stop'
            $PSNativeCommandUseErrorActionPreference = $false
            [System.IO.File]::WriteAllText($wrapperPath, $job.WrapperText, [System.Text.UTF8Encoding]::new($false))
            $wrapperWritten = $true
            Push-Location -LiteralPath $root
            try {
                $lines = @(& $zig test --test-no-exec -fno-emit-bin -target $job.Target $job.RootName 2>&1 |
                        ForEach-Object { $_.ToString() })
                $exit = [int]$LASTEXITCODE
            } finally {
                Pop-Location
            }
        } catch {
            $exit = 127
            $lines = @($_.Exception.Message)
        } finally {
            $sw.Stop()
            if ($wrapperWritten -and (Test-Path -LiteralPath $wrapperPath -PathType Leaf)) {
                Remove-Item -LiteralPath $wrapperPath -Force -ErrorAction SilentlyContinue
            }
        }
        [pscustomobject]@{
            Target   = $job.Target
            Rel      = $job.Rel
            ExitCode = $exit
            Elapsed  = $sw.Elapsed.TotalSeconds
            Output   = ($lines -join "`n")
        }
    } -ThrottleLimit $Jobs | ForEach-Object {
        $result = $_
        $done++
        if ($result.ExitCode -ne 0) {
            $failures.Add($result)
            $lines = @($result.Output -split "`r?`n")
            $first = $null
            foreach ($line in $lines) {
                if ($line.Contains(': error:')) { $first = $line; break }
            }
            if ($null -eq $first) {
                $first = $lines | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -First 1
            }
            if ($null -eq $first) { $first = '?' }
            $first = ([string]$first).Trim()
            if ($first.Length -gt 240) { $first = $first.Substring(0, 240) }
            Write-Output ("[{0}/{1}] FAIL {2} {3} ({4:F1}s): {5}" -f $done, $total, $result.Target, $result.Rel, $result.Elapsed, $first)
        } elseif ($done % 25 -eq 0 -or $done -eq $total) {
            Write-Output ("[{0}/{1}] ok ({2:F0}s elapsed)" -f $done, $total, $stopwatch.Elapsed.TotalSeconds)
        }
    }

    $stopwatch.Stop()
    Write-Output ""
    Write-Output ("checked {0} files x {1} targets in {2:F1}s; failures: {3}" -f $sortedFiles.Count, $targetList.Count, $stopwatch.Elapsed.TotalSeconds, $failures.Count)

    if ($failures.Count -gt 0) {
        foreach ($target in $targetList) {
            $targetFailures = @($failures | Where-Object { $_.Target -ceq $target })
            if ($targetFailures.Count -eq 0) { continue }
            $safeTarget = $target.Replace('-', '_')
            $path = Join-Path $bindingsRoot ('_check_failures_' + $safeTarget + '.txt')
            $detail = [System.Text.StringBuilder]::new()
            foreach ($failure in $targetFailures) {
                $text = $failure.Output
                if ([string]::IsNullOrEmpty($text)) { $text = '(no output captured)' }
                [void]$detail.Append([string]::new('=', 100)).Append("`n").Append($text).Append("`n")
            }
            [System.IO.File]::WriteAllText($path, $detail.ToString(), $Utf8NoBom)
            Write-Output ("failure details: {0}" -f $path)
        }
        $exitCode = 1
    }
} finally {
    $stopwatch.Stop()
    foreach ($path in $wrapperPaths) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        }
    }
    [Environment]::SetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', $SavedGlobalCache, 'Process')
    [Environment]::SetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', $SavedLocalCache, 'Process')
}

if (-not [string]::IsNullOrWhiteSpace($ReportPath)) {
    if (-not [System.IO.Path]::IsPathRooted($ReportPath)) { $ReportPath = Join-Path $RepoRoot $ReportPath }
    $ReportPath = [System.IO.Path]::GetFullPath($ReportPath)
    $report = [ordered]@{
        schema = 'win32zig-namespace-check-v1'
        scope = 'semantic analysis only; no link or execution'
        zigVersion = $zigVersion
        targets = $targetList.ToArray()
        namespaceFiles = $sortedFiles.Count
        checks = $total
        failures = $failures.Count
        exitCode = $exitCode
    }
    $parent = Split-Path -Parent $ReportPath
    if (-not [string]::IsNullOrEmpty($parent)) { [void](New-Item -ItemType Directory -Path $parent -Force) }
    [System.IO.File]::WriteAllText($ReportPath, ($report | ConvertTo-Json -Depth 5), $Utf8NoBom)
    Write-Output ("namespace check report: {0}" -f $ReportPath)
}

exit $exitCode
