#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
ABI cross-check: Windows SDK C headers vs generated Zig bindings, for all targets.

.DESCRIPTION
The Zig side is evaluated at comptime (@compileLog); the C side turns those facts into
_Static_asserts compiled with `zig cc -target <target>`. No executable is run, so the
same check works for x86, x86_64 and aarch64.

Layout facts are read from test/abi_dump.zig (S()/O() entries), expanded through its
local `const X = win32....;` aliases.

-BindingsDir may point to a package root containing src/root.zig (for example
zig-out/package), to that src directory itself, or to a legacy output root containing
win32.zig (for example zig-out/win32). Relative paths are resolved from the repository
root. The generated _abi_static.zig is written at the bindings root and removed when the
run finishes; the temporary directory holding abi_static.c/.obj is removed as well.

.PARAMETER BindingsDir
Bindings/package directory to check. Defaults to <repo>/zig-out/package.

.PARAMETER Targets
Zig targets to check. Defaults to $env:WIN32ZIG_TARGETS (comma separated), or
x86-windows-gnu,x86_64-windows-gnu,aarch64-windows-gnu when unset.

.PARAMETER AbiDumpPath
Layout fact list to parse. Defaults to <repo>/test/abi_dump.zig.

.EXAMPLE
pwsh -NoProfile -File tools/Test-Abi.ps1 -BindingsDir zig-out/win32 -Targets x86_64-windows-gnu
#>
#requires -Version 7.0
[CmdletBinding()]
param(
    [string]$BindingsDir,
    [string[]]$Targets,
    [string]$AbiDumpPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$RepoRoot = Split-Path -Parent $PSScriptRoot
$DefaultTargets = @('x86-windows-gnu', 'x86_64-windows-gnu', 'aarch64-windows-gnu')
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Expand-AbiExpr {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Expr,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Aliases
    )
    $expanded = $Expr
    foreach ($alias in @($Aliases.Keys)) {
        $value = ([string]$Aliases[$alias]).Replace('$', '$$')
        $expanded = [regex]::Replace($expanded, '\b' + [regex]::Escape([string]$alias) + '\b', $value)
    }
    return $expanded.Trim()
}

function Get-AbiFacts {
    param([Parameter(Mandatory = $true)][string]$Path)
    $src = [System.IO.File]::ReadAllText($Path)
    $aliases = [ordered]@{}
    foreach ($m in [regex]::Matches($src, '(?m)^\s*const (\w+) = (win32\.[^;]+);')) {
        $aliases[$m.Groups[1].Value] = $m.Groups[2].Value
    }
    $sizes = [System.Collections.Generic.List[object]]::new()
    foreach ($m in [regex]::Matches($src, 'S\("([^"]+)",\s*([^)]+)\);')) {
        $sizes.Add([pscustomobject]@{
                Name = $m.Groups[1].Value
                Expr = Expand-AbiExpr -Expr $m.Groups[2].Value -Aliases $aliases
            })
    }
    $offs = [System.Collections.Generic.List[object]]::new()
    foreach ($m in [regex]::Matches($src, 'O\("([^"]+)",\s*([^,]+),\s*"([^"]+)"\);')) {
        $offs.Add([pscustomobject]@{
                Name  = $m.Groups[1].Value
                Expr  = Expand-AbiExpr -Expr $m.Groups[2].Value -Aliases $aliases
                Field = $m.Groups[3].Value
            })
    }
    return [pscustomobject]@{ Sizes = $sizes; Offsets = $offs }
}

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

# The module root is root.zig in the package layout and win32.zig in the legacy layout.
$rootSourceName = $null
if (Test-Path -LiteralPath (Join-Path $bindingsRoot 'root.zig') -PathType Leaf) {
    $rootSourceName = 'root.zig'
} elseif (Test-Path -LiteralPath (Join-Path $bindingsRoot 'win32.zig') -PathType Leaf) {
    $rootSourceName = 'win32.zig'
} else {
    throw "cannot find root.zig or win32.zig in bindings root: $bindingsRoot"
}

if ([string]::IsNullOrWhiteSpace($AbiDumpPath)) {
    $AbiDumpPath = Join-Path $RepoRoot 'test/abi_dump.zig'
}
if (-not [System.IO.Path]::IsPathRooted($AbiDumpPath)) {
    $AbiDumpPath = Join-Path $RepoRoot $AbiDumpPath
}
$AbiDumpPath = [System.IO.Path]::GetFullPath($AbiDumpPath)
if (-not (Test-Path -LiteralPath $AbiDumpPath -PathType Leaf)) {
    throw "ABI fact list not found: $AbiDumpPath"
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

$parsed = Get-AbiFacts -Path $AbiDumpPath
$sizes = $parsed.Sizes
$offs = $parsed.Offsets
if ($sizes.Count -eq 0 -or $offs.Count -eq 0) {
    throw "no ABI facts found in $AbiDumpPath"
}

$Zig = [Environment]::GetEnvironmentVariable('ZIG', 'Process')
if ([string]::IsNullOrWhiteSpace($Zig)) {
    $Zig = 'zig'
}
$DefaultGlobalCache = Join-Path (Split-Path -Parent $RepoRoot) '.zig-global'
$DefaultLocalCache = Join-Path $RepoRoot '.zig-cache'
$SavedGlobalCache = [Environment]::GetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', 'Process')
$SavedLocalCache = [Environment]::GetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', 'Process')

$zigLines = [System.Collections.Generic.List[string]]::new()
$zigLines.Add('const win32 = @import("' + $rootSourceName + '");')
$zigLines.Add('const std = @import("std");')
$zigLines.Add('fn S(comptime name: []const u8, comptime T: type) void {')
$zigLines.Add('    @compileLog(std.fmt.comptimePrint("ABI_FACT size {s} {d} {d}", .{ name, @sizeOf(T), @alignOf(T) }));')
$zigLines.Add('}')
$zigLines.Add('fn O(comptime name: []const u8, comptime T: type, comptime f: []const u8) void {')
$zigLines.Add('    @compileLog(std.fmt.comptimePrint("ABI_FACT off {s} {s} {d}", .{ name, f, @offsetOf(T, f) }));')
$zigLines.Add('}')
$zigLines.Add('comptime {')
$zigLines.Add('    @setEvalBranchQuota(1000000);')
foreach ($entry in $sizes) {
    $zigLines.Add('    S("' + $entry.Name + '", ' + $entry.Expr + ');')
}
foreach ($entry in $offs) {
    $zigLines.Add('    O("' + $entry.Name + '", ' + $entry.Expr + ', "' + $entry.Field + '");')
}
$zigLines.Add('}')
$zigText = ($zigLines -join "`n") + "`n"

$cBase = @(
    '/* SPDX-License-Identifier: ISC */',
    '#include <winsock2.h>',
    '#include <windows.h>',
    '#include <commctrl.h>',
    '#include <shellapi.h>',
    '#include <stddef.h>'
)

$tempDir = Join-Path $RepoRoot ('.abi-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$staticPath = Join-Path $bindingsRoot '_abi_static.zig'
$cPath = Join-Path $tempDir 'abi_static.c'
$objPath = Join-Path $tempDir 'abi_static.obj'
$staticWritten = $false
$failures = 0
$exitCode = 0

try {
    [void](New-Item -ItemType Directory -Path $tempDir -Force)
    if ([string]::IsNullOrEmpty($SavedGlobalCache)) {
        [Environment]::SetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', $DefaultGlobalCache, 'Process')
    }
    if ([string]::IsNullOrEmpty($SavedLocalCache)) {
        [Environment]::SetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', $DefaultLocalCache, 'Process')
    }

    $staticWritten = $true
    [System.IO.File]::WriteAllText($staticPath, $zigText, $Utf8NoBom)

    foreach ($target in $targetList) {
        try {
            $lines = @()
            $zigExit = 1
            Push-Location -LiteralPath $bindingsRoot
            try {
                $lines = @(& $Zig test --test-no-exec -fno-emit-bin -target $target '_abi_static.zig' 2>&1 |
                        ForEach-Object { $_.ToString() })
                $zigExit = [int]$LASTEXITCODE
            } finally {
                Pop-Location
            }

            $facts = [System.Collections.Generic.List[object]]::new()
            $realErrors = [System.Collections.Generic.List[string]]::new()
            foreach ($line in $lines) {
                # A clean extraction still fails with "found compile log statement"; that
                # diagnostic is expected. Any other Zig error is a real evaluation failure.
                $em = [regex]::Match($line, '^(?:.*:\d+:\d+: |)error: (.*)$')
                if ($em.Success -and ($em.Groups[1].Value.Trim() -notmatch '^found compile log')) {
                    $realErrors.Add($line)
                }
                foreach ($fm in [regex]::Matches($line, 'ABI_FACT size ([A-Za-z0-9_]+) (\d+) (\d+)')) {
                    $facts.Add([pscustomobject]@{
                            Kind  = 'size'
                            Name  = $fm.Groups[1].Value
                            Size  = [int]$fm.Groups[2].Value
                            Align = [int]$fm.Groups[3].Value
                        })
                }
                foreach ($fm in [regex]::Matches($line, 'ABI_FACT off ([A-Za-z0-9_]+) ([A-Za-z0-9_]+) (\d+)')) {
                    $facts.Add([pscustomobject]@{
                            Kind   = 'off'
                            Name   = $fm.Groups[1].Value
                            Field  = $fm.Groups[2].Value
                            Offset = [int]$fm.Groups[3].Value
                        })
                }
            }

            if ($realErrors.Count -gt 0) {
                $failures++
                $first = $realErrors[0].Trim()
                if ($first.Length -gt 300) { $first = $first.Substring(0, 300) }
                Write-Output ("ABI FAIL {0}: Zig evaluation error: {1}" -f $target, $first)
                continue
            }
            if ($facts.Count -eq 0) {
                $failures++
                $preview = ($lines -join "`n")
                if ($preview.Length -gt 2000) { $preview = $preview.Substring(0, 2000) }
                Write-Output ("ABI FAIL {0}: no comptime facts extracted (zig exit {1})" -f $target, $zigExit)
                if ($preview.Length -gt 0) { Write-Output $preview }
                continue
            }

            $cLines = [System.Collections.Generic.List[string]]::new()
            foreach ($baseLine in $cBase) { $cLines.Add($baseLine) }
            foreach ($fact in $facts) {
                if ($fact.Kind -eq 'size') {
                    $cLines.Add('_Static_assert(sizeof(' + $fact.Name + ') == ' + $fact.Size + ', "size ' + $fact.Name + '");')
                    $cLines.Add('_Static_assert(_Alignof(' + $fact.Name + ') == ' + $fact.Align + ', "align ' + $fact.Name + '");')
                } else {
                    $cLines.Add('_Static_assert(offsetof(' + $fact.Name + ', ' + $fact.Field + ') == ' + $fact.Offset + ', "off ' + $fact.Name + '.' + $fact.Field + '");')
                }
            }
            [System.IO.File]::WriteAllText($cPath, ($cLines -join "`n") + "`n", $Utf8NoBom)

            $ccLines = @()
            $ccExit = 1
            Push-Location -LiteralPath $RepoRoot
            try {
                $ccLines = @(& $Zig cc -target $target -c $cPath -o $objPath 2>&1 |
                        ForEach-Object { $_.ToString() })
                $ccExit = [int]$LASTEXITCODE
            } finally {
                Pop-Location
            }
            if ($ccExit -ne 0) {
                $failures++
                $preview = ($ccLines -join "`n")
                if ($preview.Length -gt 4000) { $preview = $preview.Substring(0, 4000) }
                Write-Output ("ABI FAIL {0}: C header static assertions failed" -f $target)
                if ($preview.Length -gt 0) { Write-Output $preview }
            } else {
                Write-Output ("ABI OK {0}: {1} layout facts match the Windows SDK headers" -f $target, $facts.Count)
            }
        } catch {
            $failures++
            Write-Output ("ABI FAIL {0}: {1}" -f $target, $_.Exception.Message)
        }
    }

    if ($failures -gt 0) { $exitCode = 1 }
} finally {
    if ($staticWritten -and (Test-Path -LiteralPath $staticPath -PathType Leaf)) {
        Remove-Item -LiteralPath $staticPath -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $tempDir -PathType Container) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    [Environment]::SetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', $SavedGlobalCache, 'Process')
    [Environment]::SetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', $SavedLocalCache, 'Process')
}

exit $exitCode
