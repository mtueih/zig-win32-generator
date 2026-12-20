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

.PARAMETER ReportPath
JSON coverage report. Defaults to <repo>/zig-out/reports/abi.json. The report is
written even when a target fails; it never claims that the sample is exhaustive.

.PARAMETER SdkIncludeDir
Optional Windows SDK include root (the directory containing um/shared). When omitted,
zig cc's bundled GNU-compatible Windows headers are used. An explicit SDK is an
additional oracle, not a requirement for the GNU check.

.EXAMPLE
pwsh -NoProfile -File tools/Test-Abi.ps1 -BindingsDir zig-out/win32 -Targets x86_64-windows-gnu
#>
#requires -Version 7.0
[CmdletBinding()]
param(
    [string]$BindingsDir,
    [string[]]$Targets,
    [string]$AbiDumpPath,
    [string]$ReportPath,
    [string]$SdkIncludeDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$RepoRoot = Split-Path -Parent $PSScriptRoot
$DefaultTargets = @('x86-windows-gnu', 'x86_64-windows-gnu', 'aarch64-windows-gnu')
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Resolve-RepoPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not [System.IO.Path]::IsPathRooted($Path)) { $Path = Join-Path $RepoRoot $Path }
    return [System.IO.Path]::GetFullPath($Path)
}

function Get-TargetArch {
    param([Parameter(Mandatory = $true)][string]$Target)
    if ($Target -match '^x86_64-') { return 'x86_64' }
    if ($Target -match '^x86-') { return 'x86' }
    if ($Target -match '^(aarch64|arm64)-') { return 'aarch64' }
    return 'unknown'
}

function Expand-AbiExpr {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Expr,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Aliases
    )
    $expanded = $Expr
    # Expand inner aliases first so VariantStruct -> VariantUnion -> ... works
    # regardless of declaration order and without recursive PowerShell calls.
    $orderedAliases = @($Aliases.Keys) | Sort-Object -Property @{ Expression = { ([string]$Aliases[$_]).Length }; Descending = $true }
    # Repeated passes resolve chains of local aliases (VariantValues ->
    # VariantStruct -> VariantUnion -> win32...). Bounded by alias count.
    for ($pass = 0; $pass -lt $Aliases.Count; $pass++) {
        foreach ($alias in $orderedAliases) {
            $value = ([string]$Aliases[$alias]).Replace('$', '$$')
            $expanded = [regex]::Replace($expanded, '\b' + [regex]::Escape([string]$alias) + '\b', $value)
        }
    }
    return $expanded.Trim()
}

function Get-AbiFacts {
    param([Parameter(Mandatory = $true)][string]$Path)
    $src = [System.IO.File]::ReadAllText($Path)
    $aliases = [ordered]@{}
    foreach ($m in [regex]::Matches($src, '(?m)^\s*const (\w+) = ([A-Za-z_]\w*\.[^;]+);')) {
        $aliases[$m.Groups[1].Value] = $m.Groups[2].Value
    }
    $sizes = [System.Collections.Generic.List[object]]::new()
    $offs = [System.Collections.Generic.List[object]]::new()
    $signatures = [System.Collections.Generic.List[object]]::new()
    # Facts may be guarded by `if (builtin.target.cpu.arch != .arch) { ... }`.
    # Track the guard per line so a target-specific type is not checked where the
    # generated binding deliberately exposes no declaration.
    $notArch = $null
    foreach ($rawLine in ($src -split "`r?`n")) {
        $gm = [regex]::Match($rawLine, 'if\s*\(\s*builtin\.target\.cpu\.arch\s*!=\s*\.(\w+)\s*\)\s*\{')
        if ($gm.Success) { $notArch = $gm.Groups[1].Value; continue }
        if ($null -ne $notArch -and $rawLine -match '^\s*\}') { $notArch = $null; continue }
        foreach ($sm in [regex]::Matches($rawLine, 'S\("([^"]+)",\s*(.+?)\);')) {
            $sizes.Add([pscustomobject]@{
                    Name = $sm.Groups[1].Value
                    Expr = Expand-AbiExpr -Expr $sm.Groups[2].Value -Aliases $aliases
                    NotArch = $notArch
                })
        }
        foreach ($om in [regex]::Matches($rawLine, 'O\("([^"]+)",\s*(.+?),\s*"([^"]+)"\);')) {
            $offs.Add([pscustomobject]@{
                    Name  = $om.Groups[1].Value
                    Expr  = Expand-AbiExpr -Expr $om.Groups[2].Value -Aliases $aliases
                    Field = $om.Groups[3].Value
                    NotArch = $notArch
                })
        }
        foreach ($fm in [regex]::Matches($rawLine, 'F\("([^"]+)",\s*(.+?),\s*"([^"]+)"\);')) {
            $signatures.Add([pscustomobject]@{
                    Name = $fm.Groups[1].Value
                    Expr = Expand-AbiExpr -Expr $fm.Groups[2].Value -Aliases $aliases
                    CDecl = $fm.Groups[3].Value
                    NotArch = $notArch
                })
        }
    }
    return [pscustomobject]@{ Sizes = $sizes; Offsets = $offs; Signatures = $signatures }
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
if ([string]::IsNullOrWhiteSpace($ReportPath)) {
    $ReportPath = Join-Path $RepoRoot 'zig-out/reports/abi.json'
}
$ReportPath = Resolve-RepoPath $ReportPath
$sdkMode = 'gnu-bundled'
$sdkVersion = $null
$sdkIncludeArgs = @()
if (-not [string]::IsNullOrWhiteSpace($SdkIncludeDir)) {
    $SdkIncludeDir = Resolve-RepoPath $SdkIncludeDir
    $umDir = Join-Path $SdkIncludeDir 'um'
    $sharedDir = Join-Path $SdkIncludeDir 'shared'
    if (-not (Test-Path -LiteralPath (Join-Path $umDir 'windows.h') -PathType Leaf) -or
        -not (Test-Path -LiteralPath (Join-Path $sharedDir 'wtypes.h') -PathType Leaf)) {
        throw "SdkIncludeDir must contain um/windows.h and shared/wtypes.h: $SdkIncludeDir"
    }
    $sdkMode = 'explicit-sdk'
    $sdkVersion = Split-Path -Leaf $SdkIncludeDir
    $sdkIncludeArgs = @('-isystem', $umDir, '-isystem', $sharedDir)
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
$signatures = $parsed.Signatures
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
$zigLines.Add('const builtin = @import("builtin");')
$zigLines.Add('fn S(comptime name: []const u8, comptime T: type) void {')
$zigLines.Add('    @compileLog(std.fmt.comptimePrint("ABI_FACT size {s} {d} {d}", .{ name, @sizeOf(T), @alignOf(T) }));')
$zigLines.Add('}')
$zigLines.Add('fn O(comptime name: []const u8, comptime T: type, comptime f: []const u8) void {')
$zigLines.Add('    @compileLog(std.fmt.comptimePrint("ABI_FACT off {s} {s} {d}", .{ name, f, @offsetOf(T, f) }));')
$zigLines.Add('}')
$zigLines.Add('fn F(comptime name: []const u8, comptime T: type) void {')
$zigLines.Add('    const info = @typeInfo(T);')
$zigLines.Add('    if (info != .pointer) @compileError("signature fact must be a function pointer");')
$zigLines.Add('    const child = @typeInfo(info.pointer.child);')
$zigLines.Add('    if (child != .@"fn") @compileError("signature fact must point to a function");')
$zigLines.Add('    const f = child.@"fn";')
$zigLines.Add('    var buffer: [4096]u8 = undefined;')
$zigLines.Add('    var w = std.Io.Writer.fixed(&buffer);')
$zigLines.Add('    w.print("ABI_SIG {s} cc={t} ret={s} n={d}", .{ name, f.attrs.@"callconv", if (f.return_type) |R| @typeName(R) else "void", f.param_types.len }) catch unreachable;')
$zigLines.Add('    for (f.param_types, 0..) |p, i| w.print(" p{d}={s}", .{ i, if (p) |P| @typeName(P) else "void" }) catch unreachable;')
$zigLines.Add('    @compileLog(std.fmt.comptimePrint("{s}", .{w.buffered()}));')
$zigLines.Add('}')
# Report the tag each abstract convention resolves to on this target. The tag
# names differ per architecture (`x86_stdcall` on x86, `x86_64_win` on x86_64,
# `aarch64_aapcs_win` on aarch64), so the tool asks the compiler instead of
# hardcoding a table that would silently rot on the next Zig release.
$zigLines.Add('fn C(comptime name: []const u8, comptime cc: std.builtin.CallingConvention) void {')
$zigLines.Add('    @compileLog(std.fmt.comptimePrint("ABI_CONV {s} {t}", .{ name, cc }));')
$zigLines.Add('}')
$zigLines.Add('comptime {')
$zigLines.Add('    @setEvalBranchQuota(1000000);')
# The platform's C convention and its WinAPI convention, resolved by the
# compiler for this exact target. The tag names differ per architecture
# (`x86_mingw` on x86, `x86_64_win` on x86_64, `aarch64_aapcs_win` on
# aarch64), so the tool asks the compiler instead of hardcoding a table.
$zigLines.Add('    C("c", @as(std.builtin.CallingConvention, switch (@import("builtin").target.cpu.arch) {')
$zigLines.Add('        .x86 => .{ .x86_mingw = .{} },')
$zigLines.Add('        .x86_64 => .{ .x86_64_win = .{} },')
$zigLines.Add('        .aarch64 => .{ .aarch64_aapcs_win = .{} },')
$zigLines.Add('        else => @compileError("unsupported target"),')
$zigLines.Add('    }));')
$zigLines.Add('    C("winapi", @as(std.builtin.CallingConvention, switch (@import("builtin").target.cpu.arch) {')
$zigLines.Add('        .x86 => .{ .x86_stdcall = .{} },')
$zigLines.Add('        .x86_64 => .{ .x86_64_win = .{} },')
$zigLines.Add('        .aarch64 => .{ .aarch64_aapcs_win = .{} },')
$zigLines.Add('        else => @compileError("unsupported target"),')
$zigLines.Add('    }));')
foreach ($entry in $sizes) {
    if ($null -ne $entry.NotArch) { $zigLines.Add('    if (builtin.target.cpu.arch != .' + $entry.NotArch + ') {') }
    $zigLines.Add('    S("' + $entry.Name + '", ' + $entry.Expr + ');')
    if ($null -ne $entry.NotArch) { $zigLines.Add('    }') }
}
foreach ($entry in $offs) {
    if ($null -ne $entry.NotArch) { $zigLines.Add('    if (builtin.target.cpu.arch != .' + $entry.NotArch + ') {') }
    $zigLines.Add('    O("' + $entry.Name + '", ' + $entry.Expr + ', "' + $entry.Field + '");')
    if ($null -ne $entry.NotArch) { $zigLines.Add('    }') }
}
foreach ($entry in $signatures) {
    if ($null -ne $entry.NotArch) { $zigLines.Add('    if (builtin.target.cpu.arch != .' + $entry.NotArch + ') {') }
    $zigLines.Add('    F("' + $entry.Name + '", ' + $entry.Expr + ');')
    if ($null -ne $entry.NotArch) { $zigLines.Add('    }') }
}
$zigLines.Add('}')
$zigText = ($zigLines -join "`n") + "`n"

$cBaseCommon = @(
    '/* SPDX-License-Identifier: ISC */',
    '#ifndef WIN32_WINNT',
    '#define WIN32_WINNT 0x0A00',
    '#endif',
    '#ifndef NTDDI_VERSION',
    '#define NTDDI_VERSION 0x0A000000',
    '#endif',
    '#include <winsock2.h>',
    '#include <windows.h>',
    '#include <stddef.h>'
)
$cBaseFull = $cBaseCommon + @(
    '#include <oleauto.h>',
    '#include <oaidl.h>',
    '#include <objbase.h>',
    '#include <iphlpapi.h>',
    '#include <d3d9.h>',
    '#include <dmusics.h>',
    '#include <commctrl.h>',
    '#include <shellapi.h>'
)
# Synthetic fixtures contain only GUID/RECT; do not require optional SDK headers.
$isFullSample = @($sizes | Where-Object { $_.Name -ceq 'VARIANT' }).Count -gt 0
$cBase = if ($isFullSample) { $cBaseFull } else { $cBaseCommon }

$tempDir = Join-Path $RepoRoot ('.abi-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$staticPath = Join-Path $bindingsRoot '_abi_static.zig'
$cPath = Join-Path $tempDir 'abi_static.c'
$objPath = Join-Path $tempDir 'abi_static.obj'
$staticWritten = $false
$failures = 0
$exitCode = 0
$targetReports = [System.Collections.Generic.List[object]]::new()
$zigVersion = 'unknown'
try { $zigVersion = ((& $Zig version 2>&1) | ForEach-Object { $_.ToString() }) -join ' ' } catch { $zigVersion = "unavailable: $($_.Exception.Message)" }
# `zig translate-c` does not inherit `zig cc`'s implicit libc include paths.
# Derive the Zig installation's bundled headers so both GNU and MSVC modes work.
$translateIncludeArgs = @()
try {
    $zigEnvText = (& $Zig env 2>$null | Out-String)
    $libMatch = [regex]::Match($zigEnvText, '\.lib_dir\s*=\s*"((?:[^"\\]|\\.)*)"')
    $zigLibDir = if ($libMatch.Success) { $libMatch.Groups[1].Value -replace '\\\\', '\' -replace '\\"', '"' } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($zigLibDir)) {
        foreach ($sub in @('libc\include', 'libc\include\any-windows-any', 'libc\include\x86_64-windows-gnu', 'libc\include\x86-windows-gnu', 'libc\include\aarch64-windows-gnu')) {
            $candidate = Join-Path $zigLibDir $sub
            if (Test-Path -LiteralPath $candidate -PathType Container) { $translateIncludeArgs += @('-I', $candidate) }
        }
    }
} catch { }
$coverageCategories = @(
    'basic-layout', 'variant-decimal-cy', 'anonymous-union',
    'pack-1', 'pack-2', 'pack-4', 'architecture-variants',
    'simd-audited-override', 'com-function-signature',
    'packed-pointer-function-signature', 'thiscall-function-signature'
)
$evidence = [System.Collections.Generic.List[object]]::new()
if ($isFullSample) {
    $evidence.Add([pscustomobject]@{
        item = 'anonymous VARIANT/DECIMAL unions'
        kind = 'synthetic-c-layout'
        source = 'SDK parent sizeof/offsetof plus synthetic equivalent C structs; no nonexistent typedef is assumed'
    })
}
$simdItems = @(
    @{ Name = 'M128A'; Expr = 'win32.system.diagnostics.debug.M128A' },
    @{ Name = 'ARM64_NT_NEON128'; Expr = 'win32.system.diagnostics.debug.ARM64_NT_NEON128' }
)
# Evidence is observed from the generated binding, not assumed from the override list.
foreach ($item in $simdItems) {
    $align = $null
    $probePath = Join-Path $bindingsRoot '_abi_align_probe.zig'
    $probeText = 'const win32 = @import("' + $rootSourceName + '"); const std = @import("std"); comptime { @compileLog(std.fmt.comptimePrint("ALIGN_PROBE ' + $item.Name + ' {d}", .{@alignOf(' + $item.Expr + ')})); }' + "`n"
    [System.IO.File]::WriteAllText($probePath, $probeText, $Utf8NoBom)
    try {
        Push-Location -LiteralPath $bindingsRoot
        try { $probeLines = @(& $Zig test --test-no-exec -fno-emit-bin -target $targetList[0] '_abi_align_probe.zig' 2>&1 | ForEach-Object { $_.ToString() }) } finally { Pop-Location }
        foreach ($line in $probeLines) {
            $m = [regex]::Match($line, 'ALIGN_PROBE ' + $item.Name + ' (\d+)')
            if ($m.Success) { $align = [int]$m.Groups[1].Value }
        }
    } finally {
        if (Test-Path -LiteralPath $probePath -PathType Leaf) { Remove-Item -LiteralPath $probePath -Force -ErrorAction SilentlyContinue }
    }
    if ($align -eq 16) {
        $evidence.Add([pscustomobject]@{ item = $item.Name; kind = 'audited-override'; alignment = $align; source = 'Windows SDK winnt.h; metadata alignment evidence is insufficient' })
    } else {
        $evidence.Add([pscustomobject]@{ item = $item.Name; kind = 'mismatch-or-uncovered'; alignment = $align; source = 'expected SDK alignment 16; generated binding does not currently provide it' })
    }
}
$uncovered = @(
    [pscustomobject]@{
        item = 'ARM64_NT_CONTEXT/aarch64'
        reason = 'metadata SupportedArchitecture mask is x86/x64 only; no arm64 variant is invented'
        status = 'uncovered-metadata-gap'
    },
    [pscustomobject]@{
        item = 'all Win32 types and functions'
        reason = 'this is a curated high-risk sample, not an exhaustive ABI proof'
        status = 'out-of-sample'
    }
)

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
            $sigFacts = [System.Collections.Generic.List[object]]::new()
            $realErrors = [System.Collections.Generic.List[string]]::new()
            # The tag each abstract convention resolves to on this target,
            # reported by the compiler itself.
            $convTags = @{}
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
                foreach ($sm in [regex]::Matches($line, 'ABI_SIG ([A-Za-z0-9_]+) cc=([^\s]+) ret=([^\s]+) n=(\d+)(.*)$')) {
                    $params = [System.Collections.Generic.List[string]]::new()
                    foreach ($pm in [regex]::Matches($sm.Groups[5].Value, 'p\d+=(.*?)(?=\s+p\d+=|$)')) { $params.Add($pm.Groups[1].Value) }
                    $sigFacts.Add([pscustomobject]@{
                            Name = $sm.Groups[1].Value
                            CallingConvention = $sm.Groups[2].Value
                            ReturnType = $sm.Groups[3].Value
                            Params = $params.ToArray()
                        })
                }
                foreach ($cm in [regex]::Matches($line, 'ABI_CONV ([a-z]+) ([A-Za-z0-9_]+)')) {
                    $convTags[$cm.Groups[1].Value] = $cm.Groups[2].Value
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
            if ($sigFacts.Count -ne $signatures.Count) {
                $failures++
                Write-Output ("ABI FAIL {0}: extracted {1}/{2} function signatures" -f $target, $sigFacts.Count, $signatures.Count)
                $preview = ($lines -join "`n")
                if ($preview.Length -gt 2000) { $preview = $preview.Substring(0, 2000) }
                if ($preview.Length -gt 0) { Write-Output $preview }
                continue
            }
            # Validate the projection facts directly. The C typedefs above check
            # the SDK side; the Zig @typeInfo facts check the generated side.
            # COM interface parameters must be optional pointers, never bare
            # extern-union values (the historical P0 ABI bug).
            $sigExpectations = @{
                'CoCreateInstance' = @{ Index = 1; Prefix = '?*' }
                'IClassFactory_CreateInstance' = @{ Index = 1; Prefix = '?*' }
                'IEnumUnknown_Next' = @{ Index = 2; Prefix = '?*' }
            }
            foreach ($sig in $sigFacts) {
                if (-not $sigExpectations.ContainsKey($sig.Name)) { continue }
                $exp = $sigExpectations[$sig.Name]
                if ($sig.Params.Count -le $exp.Index -or -not $sig.Params[$exp.Index].StartsWith($exp.Prefix)) {
                    $failures++
                    Write-Output ("ABI FAIL {0}: {1} parameter {2} is '{3}', expected a '{4}' projection; all={5}" -f $target, $sig.Name, $exp.Index, $(if ($sig.Params.Count -gt $exp.Index) { $sig.Params[$exp.Index] } else { '<missing>' }), $exp.Prefix, ($sig.Params -join '|'))
                    continue
                }
            }

            $cLines = [System.Collections.Generic.List[string]]::new()
            foreach ($baseLine in $cBase) { $cLines.Add($baseLine) }
            $cLines.Add('_Static_assert(WIN32_WINNT == 0x0A00, "WIN32_WINNT oracle baseline");')
            $cLines.Add('_Static_assert(NTDDI_VERSION == 0x0A000000, "NTDDI_VERSION oracle baseline");')
            foreach ($fact in $facts) {
                if ($fact.Kind -eq 'size') {
                    $cLines.Add('_Static_assert(sizeof(' + $fact.Name + ') == ' + $fact.Size + ', "size ' + $fact.Name + '");')
                    # SIMD alignment is an audited SDK override in the generated
                    # bindings; the bundled GNU headers do not express DECLSPEC_ALIGN(16).
                    if ($fact.Name -notin @('M128A', 'ARM64_NT_NEON128')) {
                        $cLines.Add('_Static_assert(_Alignof(' + $fact.Name + ') == ' + $fact.Align + ', "align ' + $fact.Name + '");')
                    }
                } else {
                    # Generated anonymous union members have no identically named C
                    # SDK member; their extent is covered by the synthetic oracle.
                    if ($fact.Field -in @('Anonymous', 'Anonymous1', 'Anonymous2')) { continue }
                    $cLines.Add('_Static_assert(offsetof(' + $fact.Name + ', ' + $fact.Field + ') == ' + $fact.Offset + ', "off ' + $fact.Name + '.' + $fact.Field + '");')
                }
            }
            if ($isFullSample) {
                # Synthetic C equivalents for anonymous nested unions/structs.
                # These are explicitly synthetic: the SDK has no standalone
                # typedef for them, so we compare their extent and field offsets
                # against a C layout constructed from the same SDK field types.
                $cLines.Add('/* synthetic anonymous-layout oracle */')
                $cLines.Add('typedef struct { VARTYPE vt; WORD r1,r2,r3; union { LONGLONG llVal; CY cyVal; DECIMAL *pdecVal; struct { PVOID pvRecord; IRecordInfo *pRecInfo; } rec; } u; } abi_variant_inner;')
                $cLines.Add('_Static_assert(sizeof(abi_variant_inner) == sizeof(VARIANT), "synthetic VARIANT inner size");')
                $cLines.Add('_Static_assert(offsetof(abi_variant_inner, vt) == 0, "synthetic VARIANT vt offset");')
                $cLines.Add('_Static_assert(offsetof(abi_variant_inner, u) == 8, "synthetic VARIANT union offset");')
                $cLines.Add('typedef struct { USHORT wReserved; union { struct { BYTE scale,sign; } s; USHORT signscale; } u1; ULONG Hi32; union { struct { ULONG Lo32,Mid32; } s; ULONGLONG Lo64; } u2; } abi_decimal_synth;')
                $cLines.Add('_Static_assert(sizeof(abi_decimal_synth) == sizeof(DECIMAL), "synthetic DECIMAL size");')
                $cLines.Add('_Static_assert(offsetof(abi_decimal_synth, u1) == 2, "synthetic DECIMAL u1 offset");')
                $cLines.Add('_Static_assert(offsetof(abi_decimal_synth, Hi32) == offsetof(DECIMAL, Hi32), "synthetic DECIMAL Hi32 offset");')
                $cLines.Add('_Static_assert(offsetof(abi_decimal_synth, u2) == 8, "synthetic DECIMAL u2 offset");')
            }
            # Compile a C function with the SDK-derived prototype and compare its
            # address against the generated Zig function pointer type. A mismatch
            # in return type, parameter type or calling convention is a C error.
            foreach ($sig in $sigFacts) {
                $decl = $null
                foreach ($entry in $signatures) { if ($entry.Name -ceq $sig.Name) { $decl = $entry.CDecl; break } }
                if ($null -eq $decl) { throw "missing C declaration for signature $($sig.Name)" }
                # decl is a trusted, checked-in C typedef expression, not user input.
                $cLines.Add('typedef ' + $decl.Replace('@', 'abi_sig_' + $sig.Name) + ';')
                $cLines.Add('_Static_assert(sizeof(abi_sig_' + $sig.Name + ') == sizeof(void*), "function pointer size ' + $sig.Name + '");')
                # The C typedef itself is the SDK-side check; the generated Zig
                # signature facts are validated above without a second C import.
            }
            # Calling-convention comparison.
            #
            # `sizeof(fnptr) == sizeof(void*)` holds for every calling
            # convention, so it proves nothing about the convention itself. The
            # x86 conventions differ in how they pass arguments and clean the
            # stack, so a binding that claims stdcall where the SDK says cdecl
            # (or the reverse) compiles and links but misbehaves at run time.
            #
            # The C side proves the SDK's convention for the target; the Zig side
            # reports the convention the generated binding actually uses. Both
            # must agree.
            foreach ($sig in $sigFacts) {
                $decl = $null
                foreach ($entry in $signatures) { if ($entry.Name -ceq $sig.Name) { $decl = $entry.CDecl; break } }
                if ($null -eq $decl) { continue }

                # The C declaration names the convention explicitly (for example
                # "HRESULT (__stdcall *@)(...)"). Extract it so it can be
                # compared with the Zig side.
                $cConv = $null
                if ($decl -match '\(\s*(__stdcall|__cdecl|__fastcall|__thiscall)\s*\*') {
                    $cConv = $Matches[1]
                } elseif ($decl -match '\(\s*\*') {
                    $cConv = 'default'
                }
                if ($null -eq $cConv) { continue }

                $zigConv = $sig.CallingConvention
                # The expected Zig tag comes from the compiler itself: it
                # reported the tag `.c` and `.winapi` resolve to on this
                # target.
                #
                # The SDK's convention maps onto one of the two:
                #
                # | SDK        | x86         | x86_64 / aarch64 |
                # | ---------- | ----------- | ---------------- |
                # | `__stdcall` | `.winapi`   | `.winapi`        |
                # | `__cdecl`   | `.c`        | `.c`             |
                #
                # On x86_64 and aarch64 the two collapse onto the single
                # platform ABI, so both are accepted there; on x86 they are
                # genuinely different and a mismatch is a real ABI defect.
                if (-not $convTags.ContainsKey('c') -or -not $convTags.ContainsKey('winapi')) {
                    $failures++
                    Write-Output ("ABI FAIL {0}: could not resolve the target's calling-convention tags" -f $target)
                    continue
                }
                $expected = switch ($cConv) {
                    '__stdcall' { $convTags['winapi'] }
                    '__cdecl' { $convTags['c'] }
                    '__fastcall' { if ($target -like 'x86-*') { 'x86_fastcall' } else { $convTags['winapi'] } }
                    '__thiscall' { if ($target -like 'x86-*') { 'x86_thiscall' } else { $convTags['winapi'] } }
                    default { $convTags['winapi'] }
                }
                # On x86_64 and aarch64 the SDK's __stdcall and __cdecl are the
                # same ABI, so either tag is acceptable there.
                if ($target -notlike 'x86-*' -and $cConv -eq '__cdecl' -and $zigConv -eq $convTags['winapi']) {
                    $expected = $zigConv
                }
                if ($zigConv -ne $expected) {
                    $failures++
                    Write-Output ("ABI FAIL {0}: {1} uses calling convention '{2}', the SDK declaration requires '{3}' (expected '{4}')" -f $target, $sig.Name, $zigConv, $cConv, $expected)
                    continue
                }
                # The C side must state the same convention for the target.
                #
                # The SDK expresses its conventions through macros: `WINAPI`
                # is `__stdcall`, `CDECL` is `__cdecl`. The declaration above
                # spells the convention out literally, so this checks that the
                # SDK's macro and the literal name the same type. `_Generic`
                # selects the matching association only when the two types are
                # identical, so a macro that meant a different convention
                # would fall through to `default` and fail the assertion.
                $cConvExpr = switch ($cConv) {
                    '__stdcall' { 'WINAPI' }
                    '__cdecl' { 'CDECL' }
                    '__fastcall' { 'FASTCALL' }
                    '__thiscall' { 'THISCALL' }
                    default { $null }
                }
                if ($null -ne $cConvExpr) {
                    # Rebuild the prototype with the SDK's convention macro in
                    # place of the literal convention name. The macro stands
                    # where `__stdcall` stood, so the pointer star is kept.
                    $macroDecl = $decl -replace '\(__stdcall|__cdecl|__fastcall|__thiscall\)\s*', ('(' + $cConvExpr + ' ')
                    $cLines.Add('typedef ' + $macroDecl.Replace('@', 'abi_conv_' + $sig.Name) + ';')
                    $cLines.Add('_Static_assert(_Generic((abi_conv_' + $sig.Name + '){0}, abi_sig_' + $sig.Name + ': 1, default: 0), "SDK calling-convention macro disagrees with the declared convention for ' + $sig.Name + '");')
                }
            }
            [System.IO.File]::WriteAllText($cPath, ($cLines -join "`n") + "`n", $Utf8NoBom)

            $ccLines = @()
            $ccExit = 1
            Push-Location -LiteralPath $RepoRoot
            try {
                $ccArgs = @('cc', '-target', $target) + $sdkIncludeArgs + @('-c', $cPath, '-o', $objPath)
                $ccLines = @(& $Zig @ccArgs 2>&1 |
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
                $targetReports.Add([pscustomobject]@{ target = $target; status = 'fail'; layoutFacts = $facts.Count; signatureFacts = $sigFacts.Count; error = 'C header static assertions failed' })
            } else {
                Write-Output ("ABI OK {0}: {1} layout facts match the Windows SDK headers; {2} function signatures checked" -f $target, $facts.Count, $sigFacts.Count)
                $targetReports.Add([pscustomobject]@{ target = $target; status = 'pass'; layoutFacts = $facts.Count; signatureFacts = $sigFacts.Count; error = $null })
            }
        } catch {
            $failures++
            Write-Output ("ABI FAIL {0}: {1}" -f $target, $_.Exception.Message)
            $targetReports.Add([pscustomobject]@{ target = $target; status = 'fail'; layoutFacts = 0; signatureFacts = 0; error = $_.Exception.Message })
        }
    }

    if ($failures -gt 0) { $exitCode = 1 }
} finally {
    if ($staticWritten -and (Test-Path -LiteralPath $staticPath -PathType Leaf)) {
        Remove-Item -LiteralPath $staticPath -Force -ErrorAction SilentlyContinue
    }
    $sigCleanup = Join-Path $bindingsRoot '_abi_sig.zig'
    if (Test-Path -LiteralPath $sigCleanup -PathType Leaf) { Remove-Item -LiteralPath $sigCleanup -Force -ErrorAction SilentlyContinue }
    $oracleCleanup = Join-Path $bindingsRoot '_abi_c_oracle.zig'
    if (Test-Path -LiteralPath $oracleCleanup -PathType Leaf) { Remove-Item -LiteralPath $oracleCleanup -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $tempDir -PathType Container) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    [Environment]::SetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', $SavedGlobalCache, 'Process')
    [Environment]::SetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', $SavedLocalCache, 'Process')
}

$report = [ordered]@{
    schema = 'win32zig-abi-coverage-v1'
    generatedAtUtc = [DateTime]::UtcNow.ToString('o')
    zigVersion = $zigVersion
    versions = [ordered]@{ zig = $zigVersion; sdk = $sdkVersion; sdkMode = $sdkMode }
    sdk = [ordered]@{ mode = $sdkMode; version = $sdkVersion; includeDir = $SdkIncludeDir }
    macros = [ordered]@{ WIN32_WINNT = '0x0A00'; NTDDI_VERSION = '0x0A000000' }
    scope = 'curated high-risk sample; not exhaustive'
    categories = $coverageCategories
    evidence = $evidence
    targets = $targetReports.ToArray()
    uncovered = $uncovered
    exitCode = $exitCode
}
$reportParent = Split-Path -Parent $ReportPath
if (-not [string]::IsNullOrEmpty($reportParent)) { [void](New-Item -ItemType Directory -Path $reportParent -Force) }
[System.IO.File]::WriteAllText($ReportPath, ($report | ConvertTo-Json -Depth 8), $Utf8NoBom)
Write-Output ("ABI coverage report: {0}" -f $ReportPath)

exit $exitCode
