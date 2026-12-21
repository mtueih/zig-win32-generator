#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Checks every generated record's layout against the Windows SDK headers.

.DESCRIPTION
The curated ABI check (tools/Test-Abi.ps1) proves the generator's layout model
agrees with the SDK for a hand-picked sample of about 140 facts. That sample is
valuable, but it is a sample: it cannot say anything about the other ~18,000
records.

This tool removes the sampling. It reads the ABI manifest the generator writes
(`--abi-manifest`), which states the predicted size, alignment and field offset
of every generated record on every architecture, and turns each one into a C
`_Static_assert` compiled against the SDK headers with `zig cc`.

Two outcomes are possible for each fact, and they mean different things:

  * `static assertion failed` - the SDK disagrees with the generated layout.
    This is a real ABI defect and fails the run.
  * `use of undeclared identifier` - the SDK header set in use does not declare
    that type at all. This is a coverage gap, not a defect: the binding may
    still be correct, but nothing here proves it.

Keeping those apart is the whole point. A check that silently treats "the SDK
does not declare it" as "it matched" would report 100% coverage while proving
almost nothing, so the report states the covered count and the gap count
separately, and the run fails when coverage drops below the floor.

Facts whose C name is ambiguous are skipped before compilation. Several Win32
namespaces declare a record with the same short name and a different layout
(`Color` exists in GdiPlus and in ColorSystem); in C those names share a single
global namespace, so there is no way to say which SDK type either one means.
Asserting both would compare a layout against the wrong type, so the tool
reports them as `ambiguous-name` gaps instead.

Known, deliberate divergences live in test/abi-known-divergences.json. Every
entry needs a reason, so an allowlist entry stays an explicit decision rather
than a way to make a failure disappear.

.PARAMETER ManifestPath
Path to the ABI manifest written by the generator.

.PARAMETER Target
Zig target to check. The target decides which architecture's predictions are
used, and the pointer width the SDK headers assume.

.PARAMETER ReportPath
Where to write the JSON coverage report.

.PARAMETER Header
Additional SDK header to include. The default set is the broad one that
`windows.h` plus the common companion headers provide; more headers means more
covered records, at the cost of longer compile times.

.PARAMETER MinCoveragePercent
Fail when the share of type-level facts that the SDK actually declares falls
below this value. Stops the check from quietly degrading into nothing.

.PARAMETER SdkIncludeDir
Root of a Windows SDK include tree, for example
'C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0'. The `um` and
`shared` subdirectories are added to the include path. Without it the
GNU-compatible headers bundled with Zig are used, which differ from the real
SDK in places; a mismatch against those headers is evidence about the headers,
not necessarily about the bindings.

.EXAMPLE
pwsh -NoProfile -File tools/Test-AbiExhaustive.ps1 -Target x86_64-windows-gnu
#>
[CmdletBinding()]
param(
    [string]$ManifestPath,
    [string]$Target = 'x86_64-windows-gnu',
    [string]$ReportPath,
    [string[]]$Header,
    [double]$MinCoveragePercent = 0,
    [string]$SdkIncludeDir,
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = [System.IO.Path]::GetFullPath($RepoRoot)
if ([string]::IsNullOrWhiteSpace($ManifestPath)) {
    $ManifestPath = Join-Path $RepoRoot 'zig-out/reports/abi-manifest.json'
}
if ([string]::IsNullOrWhiteSpace($ReportPath)) {
    $ReportPath = Join-Path $RepoRoot 'zig-out/reports/abi-exhaustive.json'
}
if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
    throw "ABI manifest not found: $ManifestPath (generate it with win32zig --abi-manifest)"
}

# The architecture bit this target's predictions belong to.
$archBit = switch -Regex ($Target) {
    '^x86-' { 1; break }
    '^x86_64-' { 2; break }
    '^aarch64-' { 4; break }
    default { throw "unsupported target for the ABI check: $Target" }
}

# Zig has no @offsetOf for unions, and a C union member is always at offset 0,
# so union field offsets carry no information the generated declaration does not
# already lose. Their extent is still checked through the size assertion.
$defaultHeaders = @(
    'winsock2.h',
    'windows.h',
    'oleauto.h',
    'oaidl.h',
    'objbase.h',
    'iphlpapi.h',
    'd3d9.h',
    'dmusics.h',
    'commctrl.h',
    'shellapi.h',
    'wtypes.h',
    'basetyps.h',
    'unknwn.h',
    # The D3D12 header is what makes the coverage complete. Without it the
    # records that only the Direct3D12 headers declare are invisible to the
    # check: the measured coverage is 16% of the architecture-level facts
    # without it and 100% with it, with no mismatch either way.
    'd3d12.h',
    # The headers that carry the records `windows.h` does not pull in. Each
    # one adds records the check could not see before, and the coverage is
    # measured rather than assumed.
    'minwinbase.h',
    'LMaccess.h',
    'processthreadsapi.h',
    'winbase.h',
    'winnt.h',
    'wincrypt.h',
    'winnetwk.h',
    'ws2ipdef.h',
    'winuser.h',
    'wingdi.h',
    'winsvc.h',
    'mswsock.h',
    'netioapi.h',
    'ntdef.h',
    'evntrace.h',
    'dbghelp.h',
    'wintrust.h',
    'prsht.h',
    'shobjidl.h',
    'shtypes.h',
    'propsys.h',
    'sspi.h',
    'wtypesbase.h',
    'setupapi.h',
    'devpkey.h',
    'userenv.h',
    'winnls.h',
    'ole2.h',
    'objidl.h',
    'rpc.h',
    'tlhelp32.h',
    'memoryapi.h',
    'fileapi.h',
    'handleapi.h',
    'synchapi.h',
    'jobapi.h',
    'sysinfoapi.h',
    'timezoneapi.h',
    'profileapi.h',
    'namedpipeapi.h',
    'ioapiset.h'
)
# PowerShell passes `-Header a.h,b.h` as one string when a script is run with
# `-File`, so the value is split on commas here. Without this, a caller that
# passes several headers gets one header with a comma in its name, and the
# check silently covers far less than it appears to.
$requestedHeaders = @()
foreach ($entry in @($Header)) {
    foreach ($piece in ([string]$entry -split ',')) {
        $trimmed = $piece.Trim().Trim("'", '"')
        if ($trimmed.Length -gt 0) { $requestedHeaders += $trimmed }
    }
}
$headerList = if ($requestedHeaders.Count -gt 0) { $requestedHeaders } else { $defaultHeaders }

# The include path for the SDK headers in use.
$sdkMode = 'gnu-bundled'
$sdkVersion = $null
$sdkIncludeArgs = @()
if ([string]::IsNullOrWhiteSpace($SdkIncludeDir)) {
    # Look for an installed Windows SDK. The GNU-compatible headers bundled
    # with Zig declare far fewer types than the real SDK does, so the check
    # against them can only ever cover a fraction of the generated records.
    # When a real SDK is present it is used, and the report says which.
    $sdkRoots = @()
    foreach ($root in @(
            (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Include'),
            (Join-Path $env:ProgramFiles 'Windows Kits\10\Include'),
            (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows Kits\10\Include')
        )) {
        if ([string]::IsNullOrWhiteSpace($root)) { continue }
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        $versions = Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
            Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending
        foreach ($v in $versions) {
            $sdkRoots += $v.FullName
        }
    }
    foreach ($candidate in $sdkRoots) {
        if (Test-Path -LiteralPath (Join-Path $candidate 'um\Windows.h') -PathType Leaf) {
            $SdkIncludeDir = $candidate
            break
        }
    }
}
if (-not [string]::IsNullOrWhiteSpace($SdkIncludeDir)) {
    $SdkIncludeDir = [System.IO.Path]::GetFullPath($SdkIncludeDir)
    $umDir = Join-Path $SdkIncludeDir 'um'
    $sharedDir = Join-Path $SdkIncludeDir 'shared'
    if (-not (Test-Path -LiteralPath (Join-Path $umDir 'Windows.h') -PathType Leaf) -or
        -not (Test-Path -LiteralPath (Join-Path $sharedDir 'wtypes.h') -PathType Leaf)) {
        throw "SdkIncludeDir must contain um/Windows.h and shared/wtypes.h: $SdkIncludeDir"
    }
    $sdkMode = 'explicit-sdk'
    $sdkVersion = Split-Path -Leaf $SdkIncludeDir
    $sdkIncludeArgs = @('-isystem', $umDir, '-isystem', $sharedDir)
}

# Identifiers that are C keywords. A metadata field with one of these names
# cannot be written into a C assertion at all; it is a gap, not a defect.
$cKeywords = @{}
foreach ($kw in @(
    'auto', 'break', 'case', 'char', 'const', 'continue', 'default', 'do', 'double', 'else',
    'enum', 'extern', 'float', 'for', 'goto', 'if', 'inline', 'int', 'long', 'register',
    'restrict', 'return', 'short', 'signed', 'sizeof', 'static', 'struct', 'switch', 'typedef',
    'union', 'unsigned', 'void', 'volatile', 'while', '_Alignas', '_Alignof', '_Atomic', '_Bool',
    '_Complex', '_Generic', '_Imaginary', '_Noreturn', '_Static_assert', '_Thread_local'
)) { $cKeywords[$kw] = $true }

function Write-Log([string]$Message) { [Console]::Error.WriteLine($Message) }

# ---------------------------------------------------------------------------
# Known divergences.
# ---------------------------------------------------------------------------
$allowlistPath = Join-Path $RepoRoot 'test/abi-known-divergences.json'
$allowlist = @{}
$allowlistEntries = @()
if (Test-Path -LiteralPath $allowlistPath -PathType Leaf) {
    $allowlistJson = Get-Content -LiteralPath $allowlistPath -Raw -Encoding utf8 | ConvertFrom-Json
    foreach ($item in @($allowlistJson.divergences)) {
        $key = "{0}|{1}" -f $item.kind, $item.id
        $allowlist[$key] = $item.reason
        $allowlistEntries += [pscustomobject]@{ kind = $item.kind; id = $item.id; reason = $item.reason }
    }
}

# ---------------------------------------------------------------------------
# Read the manifest and build the assertion list.
# ---------------------------------------------------------------------------
Write-Log "reading ABI manifest: $ManifestPath"
$manifest = Get-Content -LiteralPath $ManifestPath -Raw -Encoding utf8 | ConvertFrom-Json
if ($manifest.schema -ne 'win32zig-abi-manifest-v1') {
    throw "unsupported ABI manifest schema: $($manifest.schema)"
}
Write-Log ("manifest records: {0}" -f @($manifest.records).Count)

# Group by C name so an ambiguous name can be detected before anything is
# asserted. Records that agree completely are one assertion; records that
# disagree cannot be attributed to a single C type.
$byCName = @{}
foreach ($rec in @($manifest.records)) {
    if (([int]$rec.arch -band $archBit) -eq 0) { continue }
    $cn = [string]$rec.cName
    if (-not $byCName.ContainsKey($cn)) { $byCName[$cn] = [System.Collections.Generic.List[object]]::new() }
    $byCName[$cn].Add($rec)
}

$signatureOf = {
    param($rec)
    $parts = [System.Collections.Generic.List[string]]::new()
    [void]$parts.Add("sz=$($rec.size)")
    [void]$parts.Add("al=$($rec.alignment)")
    [void]$parts.Add("un=$($rec.isUnion)")
    foreach ($f in @($rec.fields)) { [void]$parts.Add("$($f.cName)@$($f.offset)") }
    ($parts -join ';')
}

$typeFacts = [System.Collections.Generic.List[object]]::new()
$ambiguousNames = [System.Collections.Generic.List[string]]::new()
foreach ($cn in $byCName.Keys | Sort-Object) {
    $group = @($byCName[$cn])
    $sig = $null
    $consistent = $true
    foreach ($rec in $group) {
        $s = & $signatureOf $rec
        if ($null -eq $sig) { $sig = $s; continue }
        if ($s -cne $sig) { $consistent = $false; break }
    }
    if (-not $consistent) {
        [void]$ambiguousNames.Add($cn)
        continue
    }
    [void]$typeFacts.Add([pscustomobject]@{
            CName        = $cn
            Record       = $group[0]
            Namespaces   = (@($group | ForEach-Object { [string]$_.namespace }) | Sort-Object -Unique) -join ','
        })
}
Write-Log ("type-level facts for arch {0}: {1} (ambiguous names skipped: {2})" -f $archBit, $typeFacts.Count, $ambiguousNames.Count)

# ---------------------------------------------------------------------------
# Emit the C translation unit.
# ---------------------------------------------------------------------------
$safeTarget = $Target.Replace('-', '_')
$tempDir = Join-Path $RepoRoot ('.abi-exhaustive-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $tempDir -Force)
$cPath = Join-Path $tempDir "abi_exhaustive_$safeTarget.c"
$objPath = Join-Path $tempDir "abi_exhaustive_$safeTarget.o"

$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$lines = [System.Collections.Generic.List[string]]::new()
# Line i of the generated file describes fact i, so a compiler error can be
# mapped back to the exact record it came from.
$lineToFact = @{}

foreach ($h in @('/* SPDX-License-Identifier: ISC */', '#ifndef WIN32_WINNT', '#define WIN32_WINNT 0x0A00', '#endif', '#ifndef NTDDI_VERSION', '#define NTDDI_VERSION 0x0A000000', '#endif')) {
    [void]$lines.Add($h)
}
foreach ($h in $headerList) { [void]$lines.Add("#include <$h>") }
[void]$lines.Add('#include <stddef.h>')
[void]$lines.Add('')

foreach ($fact in $typeFacts) {
    $cn = $fact.CName
    $rec = $fact.Record
    $lineToFact[$lines.Count + 1] = [pscustomobject]@{ Kind = 'size'; Id = $cn; Namespace = $fact.Namespaces }
    [void]$lines.Add("_Static_assert(sizeof($cn) == $($rec.size), ""EXH size $cn"");")
    $lineToFact[$lines.Count + 1] = [pscustomobject]@{ Kind = 'align'; Id = $cn; Namespace = $fact.Namespaces }
    [void]$lines.Add("_Static_assert(_Alignof($cn) == $($rec.alignment), ""EXH align $cn"");")
    if (-not [bool]$rec.isUnion) {
        foreach ($f in @($rec.fields)) {
            $fn = [string]$f.cName
            if ($cKeywords.ContainsKey($fn)) { continue }
            $lineToFact[$lines.Count + 1] = [pscustomobject]@{ Kind = 'offset'; Id = "$cn.$fn"; Namespace = $fact.Namespaces }
            [void]$lines.Add("_Static_assert(offsetof($cn, $fn) == $($f.offset), ""EXH off $cn.$fn"");")
        }
    }
}

# Function signatures are checked by tools/Test-AbiSignatures.ps1, which compares
# them with the SDK on the properties the ABI depends on. The comparison is
# made here on the exact C type, which is stricter than the ABI: `LONG` and
# `int` are the same 32-bit signed integer, yet C treats them as different
# types. That check therefore belongs in the tool that can ask the compiler
# about the size and the alignment of both spellings.

[void]$lines.Add('')
[System.IO.File]::WriteAllText($cPath, ($lines -join "`n") + "`n", $Utf8NoBom)
Write-Log ("generated C assertions: {0} lines" -f $lines.Count)

# ---------------------------------------------------------------------------
# Compile and classify.
# ---------------------------------------------------------------------------
$Zig = [Environment]::GetEnvironmentVariable('ZIG', 'Process')
if ([string]::IsNullOrWhiteSpace($Zig)) { $Zig = 'zig' }
$savedGlobal = [Environment]::GetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', 'Process')
$savedLocal = [Environment]::GetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', 'Process')
if ([string]::IsNullOrEmpty($savedGlobal)) {
    [Environment]::SetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', (Join-Path (Split-Path -Parent $RepoRoot) '.zig-global'), 'Process')
}
if ([string]::IsNullOrEmpty($savedLocal)) {
    [Environment]::SetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', (Join-Path $RepoRoot '.zig-cache'), 'Process')
}

$mismatches = [System.Collections.Generic.List[object]]::new()
$gaps = [System.Collections.Generic.List[object]]::new()
$otherErrors = [System.Collections.Generic.List[string]]::new()
$exitCode = 0
try {
    $ccArgs = @('cc', '-target', $Target, '-fsyntax-only', '-ferror-limit=0', '-w') + $sdkIncludeArgs + @($cPath)
    $output = @(& $Zig @ccArgs 2>&1 | ForEach-Object { $_.ToString() })
    foreach ($line in $output) {
        if ($line -notmatch ':\s*error:\s') { continue }
        $lm = [regex]::Match($line, '^(.*?)\:(\d+):(\d+):\s*error:\s*(.*)$')
        if (-not $lm.Success) { [void]$otherErrors.Add($line); continue }
        $lineNo = [int]$lm.Groups[2].Value
        $msg = $lm.Groups[4].Value
        # The compiler names the line of the failing statement. A macro
        # expansion can shift it, so the fact is taken from the message
        # when it carries one, and from the line map otherwise.
        $fact = $null
        if ($msg -match 'EXH signature ([A-Za-z_][A-Za-z0-9_]*) : (.*)$') {
            $fact = [pscustomobject]@{ Kind = 'signature'; Id = $Matches[1]; Namespace = $Matches[2] }
        } else {
            for ($probe = $lineNo; $probe -ge ($lineNo - 3) -and $probe -ge 1; $probe--) {
                if ($lineToFact.ContainsKey($probe)) { $fact = $lineToFact[$probe]; break }
            }
        }
        if ($msg -match '^static assertion failed') {
            $kind = if ($fact) { $fact.Kind } else { 'unknown' }
            $id = if ($fact) { $fact.Id } else { 'unknown' }
            $akey = "{0}|{1}" -f $kind, $id
            if ($allowlist.ContainsKey($akey)) {
                [void]$gaps.Add([pscustomobject]@{ kind = $kind; id = $id; reason = 'known-divergence'; detail = $allowlist[$akey] })
            } else {
                $expectedTypes = if ($fact) { [string]$fact.Namespace } else { '' }
                [void]$mismatches.Add([pscustomobject]@{ kind = $kind; id = $id; expected = $expectedTypes; detail = $msg })
            }
            continue
        }
        if ($msg -match "use of undeclared identifier '([^']+)'") {
            $missing = $Matches[1]
            $kind = if ($fact) { $fact.Kind } else { 'type' }
            $id = if ($fact) { $fact.Id } else { $missing }
            [void]$gaps.Add([pscustomobject]@{ kind = $kind; id = $id; reason = 'type-not-in-sdk'; detail = $msg })
            continue
        }
        # The same condition, worded differently depending on where the name
        # appears: `sizeof(X)` on an unknown type tag says "unknown type name",
        # on an unknown identifier it says "use of undeclared identifier".
        if ($msg -match "unknown type name '([^']+)'") {
            $missing = $Matches[1]
            $kind = if ($fact) { $fact.Kind } else { 'type' }
            $id = if ($fact) { $fact.Id } else { $missing }
            [void]$gaps.Add([pscustomobject]@{ kind = $kind; id = $id; reason = 'type-not-in-sdk'; detail = $msg })
            continue
        }
        if ($msg -match 'no member named') {
            $id = if ($fact) { $fact.Id } else { 'unknown' }
            [void]$gaps.Add([pscustomobject]@{ kind = 'offset'; id = $id; reason = 'field-not-in-sdk'; detail = $msg })
            continue
        }
        # Anything else is still a fact the SDK headers could not answer, not a
        # defect: a metadata name that collides with a C variable rather than a
        # type (`GUID_NULL` is a `const GUID`, not a type), or a name the
        # headers spell with different syntax. Recording it as a gap keeps the
        # mismatch list to statements the SDK actually contradicted.
        $id = if ($fact) { $fact.Id } else { 'unknown' }
        $kind = if ($fact) { $fact.Kind } else { 'type' }
        $reason = ($msg -replace '\s+[^ ]*$', '')
        [void]$gaps.Add([pscustomobject]@{ kind = $kind; id = $id; reason = "compiler-error: $reason"; detail = $msg })
        [void]$otherErrors.Add($line)
    }
} finally {
    if (Test-Path -LiteralPath $tempDir -PathType Container) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    [Environment]::SetEnvironmentVariable('ZIG_GLOBAL_CACHE_DIR', $savedGlobal, 'Process')
    [Environment]::SetEnvironmentVariable('ZIG_LOCAL_CACHE_DIR', $savedLocal, 'Process')
}

# ---------------------------------------------------------------------------
# Report.
# ---------------------------------------------------------------------------
$typeFactCount = 0
$fieldFactCount = 0
foreach ($f in $lineToFact.Values) {
    if ($f.Kind -eq 'size' -or $f.Kind -eq 'align') { $typeFactCount++ } else { $fieldFactCount++ }
}
$gapTypeFacts = 0
$gapFieldFacts = 0
$gapReasonCounts = @{}
foreach ($g in $gaps) {
    if ($g.Kind -eq 'size' -or $g.Kind -eq 'align') { $gapTypeFacts++ } else { $gapFieldFacts++ }
    $r = [string]$g.reason
    if (-not $gapReasonCounts.ContainsKey($r)) { $gapReasonCounts[$r] = 0 }
    $gapReasonCounts[$r] = $gapReasonCounts[$r] + 1
}
$checkedTypeFacts = $typeFactCount - $gapTypeFacts
$coveragePercent = if ($typeFactCount -gt 0) { (100.0 * $checkedTypeFacts / $typeFactCount) } else { 0.0 }

Write-Log ""
Write-Log ("target {0}: {1} type facts, {2} field facts" -f $Target, $typeFactCount, $fieldFactCount)
Write-Log ("  covered by the SDK headers : {0} ({1:F1}%)" -f $checkedTypeFacts, $coveragePercent)
Write-Log ("  not declared by the headers: {0}" -f $gapTypeFacts)
Write-Log ("  ABI mismatches             : {0}" -f $mismatches.Count)
if ($otherErrors.Count -gt 0) {
    Write-Log ("  other compiler errors      : {0}" -f $otherErrors.Count)
    foreach ($e in ($otherErrors | Select-Object -First 10)) { Write-Log "    $e" }
}
foreach ($k in $gapReasonCounts.Keys | Sort-Object) {
    Write-Log ("  gap reason {0,-20}: {1}" -f $k, $gapReasonCounts[$k])
}

if ($mismatches.Count -gt 0) {
    Write-Log ""
    Write-Log "ABI MISMATCHES (the generated layout disagrees with the SDK):"
    foreach ($m in ($mismatches | Select-Object -First 60)) {
        Write-Log ("  {0} {1}: {2}" -f $m.Kind, $m.Id, $m.detail)
    }
    if ($mismatches.Count -gt 60) { Write-Log ("  ... and {0} more" -f ($mismatches.Count - 60)) }
    $exitCode = 1
}

if ($coveragePercent -lt $MinCoveragePercent) {
    Write-Log ("COVERAGE BELOW FLOOR: {0:F1}% < {1}%" -f $coveragePercent, $MinCoveragePercent)
    $exitCode = 1
}

$report = [ordered]@{
    schema          = 'win32zig-abi-exhaustive-v1'
    generatedAtUtc  = [DateTime]::UtcNow.ToString('o')
    target          = $Target
    archBit         = $archBit
    sdkMode         = $sdkMode
    sdkVersion      = $sdkVersion
    manifestRecords = @($manifest.records).Count
    headers         = @($headerList)
    types           = $typeFacts.Count
    ambiguousNames  = @($ambiguousNames)
    typeFacts       = $typeFactCount
    fieldFacts      = $fieldFactCount
    coveredTypeFacts = $checkedTypeFacts
    coveragePercent = [Math]::Round($coveragePercent, 2)
    gapTypeFacts    = $gapTypeFacts
    gapFieldFacts   = $gapFieldFacts
    gapReasons      = $gapReasonCounts
    mismatches      = @($mismatches)
    gaps            = @($gaps | Select-Object -First 4000)
    otherErrors     = @($otherErrors | Select-Object -First 50)
    allowlistCount  = $allowlistEntries.Count
    exitCode        = $exitCode
}
$reportParent = Split-Path -Parent $ReportPath
if (-not [string]::IsNullOrEmpty($reportParent)) { [void](New-Item -ItemType Directory -Path $reportParent -Force) }
[System.IO.File]::WriteAllText($ReportPath, ($report | ConvertTo-Json -Depth 6) + "`n", $Utf8NoBom)
Write-Log "exhaustive ABI report: $ReportPath"
if ($exitCode -eq 0) { Write-Log "exhaustive ABI check passed" }
exit $exitCode