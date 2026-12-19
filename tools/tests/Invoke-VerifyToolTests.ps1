#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Runs synthetic-fixture tests for tools/Test-AllNamespaces.ps1 and tools/Test-Abi.ps1.

.DESCRIPTION
Creates small generated-layout fixtures under the system temp directory and exercises
both verification tools with the local Zig compiler. Covers the package layout
(src/root.zig + src/win32), direct src paths, the legacy layout (win32.zig + win32),
success and failure paths, environment overrides, and temporary-file cleanup.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$ToolsDir = Join-Path $RepoRoot 'tools'
$Pwsh = Join-Path $PSHOME 'pwsh.exe'
if (-not (Test-Path -LiteralPath $Pwsh -PathType Leaf)) { $Pwsh = 'pwsh' }
$TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('verify-tools-test-' + [guid]::NewGuid().ToString('N'))
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$script:Passed = 0
$script:Failed = 0

function Write-Utf8 {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text
    )
    $parent = Split-Path -Parent $Path
    if (-not [string]::IsNullOrEmpty($parent)) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }
    [System.IO.File]::WriteAllText($Path, ($Text -replace "`r`n", "`n"), $Utf8NoBom)
}

function Invoke-TestScript {
    param(
        [Parameter(Mandatory = $true)][string]$Script,
        [string[]]$Arguments = @(),
        [hashtable]$EnvironmentOverrides = @{}
    )
    $scriptPath = Join-Path $ToolsDir $Script
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        throw "missing script: $scriptPath"
    }
    $saved = @{}
    foreach ($key in @($EnvironmentOverrides.Keys)) {
        $saved[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
        [Environment]::SetEnvironmentVariable($key, [string]$EnvironmentOverrides[$key], 'Process')
    }
    try {
        $lines = @(& $Pwsh -NoProfile -File $scriptPath @Arguments 2>&1 | ForEach-Object { $_.ToString() })
        $code = [int]$LASTEXITCODE
    } finally {
        foreach ($key in @($EnvironmentOverrides.Keys)) {
            [Environment]::SetEnvironmentVariable($key, $saved[$key], 'Process')
        }
    }
    return [pscustomobject]@{ ExitCode = $code; Output = ($lines -join "`n") }
}

function Assert-True {
    param([bool]$Condition, [Parameter(Mandatory = $true)][string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Match {
    param(
        [AllowEmptyString()][string]$Text,
        [Parameter(Mandatory = $true)][string]$Pattern,
        [Parameter(Mandatory = $true)][string]$Message
    )
    if ($Text -notmatch $Pattern) {
        throw "$Message`n--- output ---`n$Text"
    }
}

function Invoke-TestCase {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    try {
        & $Body
        $script:Passed++
        Write-Output "PASS $Name"
    } catch {
        $script:Failed++
        Write-Output "FAIL $Name`: $($_.Exception.Message)"
    }
}

function Get-AbiTempDirs {
    return @(Get-ChildItem -LiteralPath $RepoRoot -Force -Filter '.abi-test-*' -ErrorAction SilentlyContinue |
            ForEach-Object { $_.FullName })
}

function Assert-AbiClean {
    param(
        [Parameter(Mandatory = $true)][string]$BindingsRoot,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$BeforeTempDirs
    )
    Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $BindingsRoot '_abi_static.zig'))) -Message '_abi_static.zig was not cleaned up'
    $leftovers = @(Get-AbiTempDirs | Where-Object { $BeforeTempDirs -notcontains $_ })
    Assert-True -Condition ($leftovers.Count -eq 0) -Message "temporary ABI directory was not cleaned up: $($leftovers -join ', ')"
}

function Assert-NoCheckWrappers {
    param([Parameter(Mandatory = $true)][string]$BindingsRoot)
    $wrappers = @(Get-ChildItem -LiteralPath $BindingsRoot -Recurse -File -Filter '_check_*.zig' -ErrorAction SilentlyContinue)
    Assert-True -Condition ($wrappers.Count -eq 0) -Message "wrapper files were not cleaned up: $(($wrappers | ForEach-Object { $_.FullName }) -join ', ')"
}

function New-AbiFixture {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$FactLines,
        [string]$RectDecl = 'pub const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };'
    )
    Write-Utf8 -Path (Join-Path $Root 'src/root.zig') -Text (
        'pub const zig = @import("win32/zig.zig");' + "`n" +
        'pub const foundation = @import("win32/foundation.zig");' + "`n")
    Write-Utf8 -Path (Join-Path $Root 'src/win32/zig.zig') -Text (
        'pub const Guid = extern struct { data1: u32, data2: u16, data3: u16, data4: [8]u8 };' + "`n")
    Write-Utf8 -Path (Join-Path $Root 'src/win32/foundation.zig') -Text ($RectDecl + "`n")

    $dumpLines = [System.Collections.Generic.List[string]]::new()
    $dumpLines.Add('// SPDX-License-Identifier: ISC')
    $dumpLines.Add('const std = @import("std");')
    $dumpLines.Add('const win32 = @import("root.zig");')
    $dumpLines.Add('fn S(comptime name: []const u8, comptime T: type) void {')
    $dumpLines.Add('    std.debug.print("size {s} {d} {d}\n", .{ name, @sizeOf(T), @alignOf(T) });')
    $dumpLines.Add('}')
    $dumpLines.Add('fn O(comptime name: []const u8, comptime T: type, comptime f: []const u8) void {')
    $dumpLines.Add('    std.debug.print("off {s} {s} {d}\n", .{ name, f, @offsetOf(T, f) });')
    $dumpLines.Add('}')
    $dumpLines.Add('pub fn main() void {')
    foreach ($line in $FactLines) { $dumpLines.Add($line) }
    $dumpLines.Add('}')
    $dumpPath = Join-Path $Root 'dump.zig'
    Write-Utf8 -Path $dumpPath -Text (($dumpLines -join "`n") + "`n")
    return $dumpPath
}

function New-NamespaceFixture {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [switch]$Legacy
    )
    $src = if ($Legacy) { $Root } else { Join-Path $Root 'src' }
    $win = Join-Path $src 'win32'
    $aZig = @(
        'pub const answer: u32 = 42;',
        'pub fn get() u32 { return answer; }',
        'test { _ = get(); }'
    ) -join "`n"
    Write-Utf8 -Path (Join-Path $win 'a.zig') -Text ($aZig + "`n")
    $bZig = @(
        'const a = @import("../a.zig");',
        'pub const Pair = struct { x: u32, y: u32 };',
        'pub fn make() Pair { return .{ .x = a.answer, .y = a.answer + 1 }; }',
        'test { _ = make(); }'
    ) -join "`n"
    Write-Utf8 -Path (Join-Path $win 'sub/b.zig') -Text ($bZig + "`n")
    # These two flatten to the same legacy wrapper name (win32_a_b) on purpose.
    $flatZig = @(
        'pub const value: u32 = 7;',
        'test { _ = value; }'
    ) -join "`n"
    Write-Utf8 -Path (Join-Path $win 'a_b.zig') -Text ($flatZig + "`n")
    Write-Utf8 -Path (Join-Path $win 'a/b.zig') -Text ($flatZig + "`n")
    if ($Legacy) {
        Write-Utf8 -Path (Join-Path $Root 'win32.zig') -Text (
            'pub const a = @import("win32/a.zig");' + "`n" +
            'pub const sub = @import("win32/sub/b.zig");' + "`n")
    } else {
        Write-Utf8 -Path (Join-Path $Root 'src/root.zig') -Text (
            'pub const a = @import("win32/a.zig");' + "`n" +
            'pub const sub = @import("win32/sub/b.zig");' + "`n")
    }
    # Deliberately invalid Zig: the checker must skip zig.zig when enumerating modules.
    Write-Utf8 -Path (Join-Path $win 'zig.zig') -Text "this file is deliberately not valid Zig; zig.zig must be skipped`n"
}

$happyFacts = @(
    '    S("GUID", win32.zig.Guid);',
    '    const F = win32.foundation;',
    '    S("RECT", F.RECT); O("RECT", F.RECT, "left"); O("RECT", F.RECT, "top"); O("RECT", F.RECT, "right"); O("RECT", F.RECT, "bottom");'
)

try {
    [void][System.IO.Directory]::CreateDirectory($TestRoot)

    Invoke-TestCase 'Test-Abi: package root, alias expansion, cleanup' {
        $root = Join-Path $TestRoot 'abi-ok'
        $dump = New-AbiFixture -Root $root -FactLines $happyFacts
        $report = Join-Path $root 'reports/abi.json'
        $before = @(Get-AbiTempDirs)
        $r = Invoke-TestScript -Script 'Test-Abi.ps1' -Arguments @(
            '-BindingsDir', $root, '-AbiDumpPath', $dump, '-Targets', 'x86_64-windows-gnu', '-ReportPath', $report)
        Assert-True -Condition ($r.ExitCode -eq 0) -Message "expected exit 0, got $($r.ExitCode)`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'ABI OK x86_64-windows-gnu: 6 layout facts match the Windows SDK headers' -Message 'missing ABI OK summary'
        Assert-True -Condition (Test-Path -LiteralPath $report -PathType Leaf) -Message 'ABI coverage report was not written'
        $coverage = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
        Assert-True -Condition ($coverage.schema -eq 'win32zig-abi-coverage-v1') -Message 'unexpected ABI coverage schema'
        foreach ($field in @('versions', 'macros', 'categories', 'targets', 'uncovered')) {
            Assert-True -Condition ($null -ne $coverage.PSObject.Properties[$field]) -Message "ABI coverage report missing $field"
        }
        Assert-AbiClean -BindingsRoot (Join-Path $root 'src') -BeforeTempDirs $before
    }

    Invoke-TestCase 'Test-Abi: direct src path and WIN32ZIG_TARGETS env' {
        $root = Join-Path $TestRoot 'abi-src'
        $dump = New-AbiFixture -Root $root -FactLines $happyFacts
        $before = @(Get-AbiTempDirs)
        $r = Invoke-TestScript -Script 'Test-Abi.ps1' -Arguments @(
            '-BindingsDir', (Join-Path $root 'src'), '-AbiDumpPath', $dump) -EnvironmentOverrides @{ WIN32ZIG_TARGETS = 'x86_64-windows-gnu' }
        Assert-True -Condition ($r.ExitCode -eq 0) -Message "expected exit 0, got $($r.ExitCode)`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'ABI OK x86_64-windows-gnu: 6 layout facts' -Message 'missing ABI OK summary for direct src path'
        Assert-AbiClean -BindingsRoot (Join-Path $root 'src') -BeforeTempDirs $before
    }

    Invoke-TestCase 'Test-Abi: C static assertion mismatch fails and cleans up' {
        $root = Join-Path $TestRoot 'abi-mismatch'
        $dump = New-AbiFixture -Root $root -RectDecl 'pub const RECT = extern struct { left: i32, top: i32 };' -FactLines @(
            '    S("GUID", win32.zig.Guid);',
            '    const F = win32.foundation;',
            '    S("RECT", F.RECT); O("RECT", F.RECT, "left");'
        )
        $before = @(Get-AbiTempDirs)
        $r = Invoke-TestScript -Script 'Test-Abi.ps1' -Arguments @(
            '-BindingsDir', $root, '-AbiDumpPath', $dump, '-Targets', 'x86_64-windows-gnu')
        Assert-True -Condition ($r.ExitCode -eq 1) -Message "expected exit 1, got $($r.ExitCode)`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'ABI FAIL x86_64-windows-gnu: C header static assertions failed' -Message 'missing C assertion failure'
        Assert-AbiClean -BindingsRoot (Join-Path $root 'src') -BeforeTempDirs $before
    }

    Invoke-TestCase 'Test-Abi: real Zig evaluation error is reported, not hidden by compileLog' {
        $root = Join-Path $TestRoot 'abi-zig-error'
        $dump = New-AbiFixture -Root $root -FactLines @(
            '    S("GUID", win32.zig.Guid);',
            '    const F = win32.foundation;',
            '    S("NOPE", win32.foundation.NOPE);',
            '    S("RECT", F.RECT); O("RECT", F.RECT, "left");'
        )
        $before = @(Get-AbiTempDirs)
        $r = Invoke-TestScript -Script 'Test-Abi.ps1' -Arguments @(
            '-BindingsDir', $root, '-AbiDumpPath', $dump, '-Targets', 'x86_64-windows-gnu')
        Assert-True -Condition ($r.ExitCode -eq 1) -Message "expected exit 1, got $($r.ExitCode)`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'ABI FAIL x86_64-windows-gnu: Zig evaluation error:' -Message 'real Zig error was not reported'
        Assert-True -Condition ($r.Output -notmatch 'ABI OK') -Message "unexpected ABI OK for broken fixture`n$($r.Output)"
        Assert-AbiClean -BindingsRoot (Join-Path $root 'src') -BeforeTempDirs $before
    }

    Invoke-TestCase 'Test-Abi: missing facts fail cleanly' {
        $root = Join-Path $TestRoot 'abi-no-facts'
        $dump = New-AbiFixture -Root $root -FactLines @()
        $before = @(Get-AbiTempDirs)
        $r = Invoke-TestScript -Script 'Test-Abi.ps1' -Arguments @(
            '-BindingsDir', $root, '-AbiDumpPath', $dump, '-Targets', 'x86_64-windows-gnu')
        Assert-True -Condition ($r.ExitCode -ne 0) -Message "expected nonzero exit`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'no ABI facts found' -Message 'missing no-facts diagnostic'
        Assert-AbiClean -BindingsRoot (Join-Path $root 'src') -BeforeTempDirs $before
    }

    Invoke-TestCase 'Test-AllNamespaces: package layout, zig.zig skipped, wrappers cleaned' {
        $root = Join-Path $TestRoot 'ns-package'
        New-NamespaceFixture -Root $root
        $r = Invoke-TestScript -Script 'Test-AllNamespaces.ps1' -Arguments @(
            '-BindingsDir', $root, '-Targets', 'x86_64-windows-gnu', '-Jobs', '2')
        Assert-True -Condition ($r.ExitCode -eq 0) -Message "expected exit 0, got $($r.ExitCode)`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'checked 4 files x 1 targets in [0-9.]+s; failures: 0' -Message 'missing summary for package layout'
        Assert-NoCheckWrappers -BindingsRoot (Join-Path $root 'src')
    }

    Invoke-TestCase 'Test-AllNamespaces: direct src path and WIN32ZIG_TARGETS env' {
        $root = Join-Path $TestRoot 'ns-src'
        New-NamespaceFixture -Root $root
        $r = Invoke-TestScript -Script 'Test-AllNamespaces.ps1' -Arguments @(
            '-BindingsDir', (Join-Path $root 'src')) -EnvironmentOverrides @{ WIN32ZIG_TARGETS = 'x86_64-windows-gnu' }
        Assert-True -Condition ($r.ExitCode -eq 0) -Message "expected exit 0, got $($r.ExitCode)`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'checked 4 files x 1 targets in [0-9.]+s; failures: 0' -Message 'missing summary for direct src path'
        Assert-NoCheckWrappers -BindingsRoot (Join-Path $root 'src')
    }

    Invoke-TestCase 'Test-AllNamespaces: legacy layout' {
        $root = Join-Path $TestRoot 'ns-legacy'
        New-NamespaceFixture -Root $root -Legacy
        $r = Invoke-TestScript -Script 'Test-AllNamespaces.ps1' -Arguments @(
            '-BindingsDir', $root, '-Targets', 'x86_64-windows-gnu', '-Jobs', '2')
        Assert-True -Condition ($r.ExitCode -eq 0) -Message "expected exit 0, got $($r.ExitCode)`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'checked 4 files x 1 targets in [0-9.]+s; failures: 0' -Message 'missing summary for legacy layout'
        Assert-NoCheckWrappers -BindingsRoot $root
    }

    Invoke-TestCase 'Test-AllNamespaces: namespace failure is reported and details are written' {
        $root = Join-Path $TestRoot 'ns-failure'
        New-NamespaceFixture -Root $root
        $badZig = @(
            'pub fn broken() u32 {',
            '    const value: u8 = "not a u8";',
            '    return value;',
            '}',
            'test { _ = broken(); }'
        ) -join "`n"
        Write-Utf8 -Path (Join-Path $root 'src/win32/bad.zig') -Text ($badZig + "`n")
        $r = Invoke-TestScript -Script 'Test-AllNamespaces.ps1' -Arguments @(
            '-BindingsDir', $root, '-Targets', 'x86_64-windows-gnu', '-Jobs', '2')
        Assert-True -Condition ($r.ExitCode -eq 1) -Message "expected exit 1, got $($r.ExitCode)`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'FAIL x86_64-windows-gnu win32/bad\.zig \([0-9.]+s\):' -Message 'missing FAIL line'
        Assert-Match -Text $r.Output -Pattern 'checked 5 files x 1 targets in [0-9.]+s; failures: 1' -Message 'missing failure summary'
        $detailsPath = Join-Path $root 'src/_check_failures_x86_64_windows_gnu.txt'
        Assert-True -Condition (Test-Path -LiteralPath $detailsPath -PathType Leaf) -Message "failure details file missing: $detailsPath"
        $details = [System.IO.File]::ReadAllText($detailsPath)
        Assert-Match -Text $details -Pattern 'error:' -Message 'failure details do not contain an error diagnostic'
        Assert-NoCheckWrappers -BindingsRoot (Join-Path $root 'src')
    }

    Invoke-TestCase 'Test-AllNamespaces: missing Zig executable fails every job and cleans up' {
        $root = Join-Path $TestRoot 'ns-missing-zig'
        New-NamespaceFixture -Root $root
        $r = Invoke-TestScript -Script 'Test-AllNamespaces.ps1' -Arguments @(
            '-BindingsDir', $root, '-Targets', 'x86_64-windows-gnu', '-Jobs', '2') -EnvironmentOverrides @{ ZIG = 'verify-tools-no-such-zig-exe' }
        Assert-True -Condition ($r.ExitCode -eq 1) -Message "expected exit 1, got $($r.ExitCode)`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'checked 4 files x 1 targets in [0-9.]+s; failures: 4' -Message 'missing failure summary for missing Zig'
        $detailsPath = Join-Path $root 'src/_check_failures_x86_64_windows_gnu.txt'
        Assert-True -Condition (Test-Path -LiteralPath $detailsPath -PathType Leaf) -Message "failure details file missing: $detailsPath"
        Assert-NoCheckWrappers -BindingsRoot (Join-Path $root 'src')
    }

    Invoke-TestCase 'Test-AllNamespaces: empty namespace tree is an error, not a silent pass' {
        $root = Join-Path $TestRoot 'ns-empty'
        [void][System.IO.Directory]::CreateDirectory((Join-Path $root 'src/win32'))
        $r = Invoke-TestScript -Script 'Test-AllNamespaces.ps1' -Arguments @(
            '-BindingsDir', $root, '-Targets', 'x86_64-windows-gnu')
        Assert-True -Condition ($r.ExitCode -ne 0) -Message "expected nonzero exit for empty tree`n$($r.Output)"
        Assert-Match -Text $r.Output -Pattern 'no generated namespace \.zig files found' -Message 'missing empty-tree diagnostic'
    }
} finally {
    if (Test-Path -LiteralPath $TestRoot) {
        Remove-Item -LiteralPath $TestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ""
Write-Output "verify tool tests: $script:Passed passed, $script:Failed failed"
if ($script:Failed -gt 0) { exit 1 }
exit 0
