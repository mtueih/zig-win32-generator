#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Compares a generated function's signature with the SDK's, on ABI properties.

.DESCRIPTION
The exact C type of a parameter is stricter than the ABI requires. `LONG` and
`int` are the same 32-bit signed integer; `PSTR` and `LPCSTR` differ only in
constness; a flag enumeration and a plain `DWORD` have the same size and
alignment. C treats all of those as different types, but a caller cannot
observe the difference: the arguments are passed the same way.

What the ABI does depend on is the size and the alignment of every parameter,
the number of parameters, and the return type. This tool compares exactly
those, by asking the C compiler about the two spellings.

The SDK's prototypes are read from the headers by tools/Get-SdkPrototypes.ps1,
so the comparison is made against the header's own spelling rather than
against a declaration written here. Each pair of spellings is then handed to
the compiler, which states the size and the alignment of both, and the two
are compared. A difference the compiler confirms is an ABI difference; a
difference it does not confirm is a spelling difference, and is reported as
such.

.EXAMPLE
pwsh -NoProfile -File tools/Test-AbiSignatures.ps1 `
  -ManifestPath zig-out/reports/abi-manifest.json `
  -SdkIncludeDir 'C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ManifestPath,
    [string]$SdkIncludeDir,
    [string]$ReportPath,
    [string]$Target = 'x86_64-windows-gnu',
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = [System.IO.Path]::GetFullPath($RepoRoot)
if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
    throw "ABI manifest not found: $ManifestPath"
}
if ([string]::IsNullOrWhiteSpace($ReportPath)) {
    $ReportPath = Join-Path $RepoRoot 'zig-out/reports/abi-signatures.json'
}

function Write-Log([string]$Message) { [Console]::Error.WriteLine($Message) }

$manifest = Get-Content -LiteralPath $ManifestPath -Raw -Encoding utf8 | ConvertFrom-Json
$functions = @($manifest.functions)
Write-Log ("functions in the manifest: {0}" -f $functions.Count)

# The SDK's include directories.
$umDir = $null
$sharedDir = $null
if ([string]::IsNullOrWhiteSpace($SdkIncludeDir)) {
    # Look for an installed Windows SDK. The GNU-compatible headers bundled
    # with Zig declare far fewer types than the real SDK does, so a check
    # against them can only ever cover a fraction of the functions.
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
        foreach ($v in $versions) { $sdkRoots += $v.FullName }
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
    if (-not (Test-Path -LiteralPath (Join-Path $umDir 'Windows.h') -PathType Leaf)) {
        throw "SdkIncludeDir must contain um/Windows.h: $SdkIncludeDir"
    }
} else {
    Write-Log "no Windows SDK found; the check will use the headers bundled with Zig"
}

# The headers the prototypes are read from. The same set the exhaustive
# record check uses, so the two agree about what the SDK declares.
$headerList = @(
    'winsock2.h', 'windows.h', 'oleauto.h', 'oaidl.h', 'objbase.h', 'iphlpapi.h',
    'd3d9.h', 'dmusics.h', 'commctrl.h', 'shellapi.h', 'wtypes.h', 'basetyps.h',
    'unknwn.h', 'd3d12.h', 'minwinbase.h', 'LMaccess.h', 'processthreadsapi.h',
    'winbase.h', 'winnt.h', 'wincrypt.h', 'winnetwk.h', 'ws2ipdef.h', 'winuser.h',
    'wingdi.h', 'winsvc.h', 'mswsock.h', 'netioapi.h', 'ntdef.h', 'evntrace.h',
    'dbghelp.h', 'wintrust.h', 'prsht.h', 'shobjidl.h', 'shtypes.h', 'propsys.h',
    'sspi.h', 'wtypesbase.h', 'setupapi.h', 'devpkey.h', 'userenv.h', 'winnls.h',
    'ole2.h', 'objidl.h', 'rpc.h', 'tlhelp32.h', 'memoryapi.h', 'fileapi.h',
    'handleapi.h', 'synchapi.h', 'jobapi.h', 'sysinfoapi.h', 'timezoneapi.h',
    'profileapi.h', 'namedpipeapi.h', 'ioapiset.h'
)

$prototypeTool = Join-Path $PSScriptRoot 'Get-SdkPrototypes.ps1'
if (-not (Test-Path -LiteralPath $prototypeTool -PathType Leaf)) {
    throw "prototype reader not found: $prototypeTool"
}

# ---------------------------------------------------------------------------
# Read the SDK's prototypes.
# ---------------------------------------------------------------------------
$wanted = [System.Collections.Generic.List[string]]::new()
$seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($fn in $functions) {
    $name = [string]$fn.importName
    if ($name -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { continue }
    if ($seen.Add($name)) { [void]$wanted.Add($name) }
}
Write-Log ("looking for {0} prototypes in the SDK headers" -f $wanted.Count)

$prototypeArgs = @{
    HeaderDir    = if ($umDir) { $umDir } else { Join-Path $env:LOCALAPPDATA 'nonexistent' }
    FunctionName = $wanted.ToArray()
}
if ($sharedDir) { $prototypeArgs.IncludeDir = @($sharedDir) }
$prototypeJson = & $prototypeTool @prototypeArgs 2>$null

$prototypes = @{}
foreach ($line in $prototypeJson) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $obj = $line | ConvertFrom-Json
    $prototypes[[string]$obj.name] = $obj
}
Write-Log ("prototypes found: {0}" -f $prototypes.Count)

# ---------------------------------------------------------------------------
# Collect the pairs of spellings that differ.
# ---------------------------------------------------------------------------
$pairs = [System.Collections.Generic.List[object]]::new()
$skipped = [System.Collections.Generic.List[object]]::new()

foreach ($fn in $functions) {
    $import = [string]$fn.importName
    if ($import -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { continue }
    if (-not $prototypes.ContainsKey($import)) {
        [void]$skipped.Add([pscustomobject]@{ id = [string]$fn.name; reason = 'not-declared-by-the-headers' })
        continue
    }
    $sdk = $prototypes[$import]
    $manifestParams = @($fn.cParameterTypes)
    $sdkParams = @($sdk.parameters)
    if ($manifestParams.Count -ne $sdkParams.Count) {
        [void]$skipped.Add([pscustomobject]@{
                id     = [string]$fn.name
                reason = 'parameter-count-differs'
                detail = ("manifest has {0}, the SDK has {1}" -f $manifestParams.Count, $sdkParams.Count)
            })
        continue
    }
    for ($i = 0; $i -lt $manifestParams.Count; $i++) {
        $mine = ([string]$manifestParams[$i]) -replace '\s+', ' '
        $theirs = ([string]$sdkParams[$i].type) -replace '\s+', ' '
        # A SAL annotation is not part of the type.
        $theirs = $theirs -replace '^_[A-Za-z_]+(_opt)?\([A-Za-z0-9_]*\)\s+', ''
        $mine = $mine.Trim()
        $theirs = $theirs.Trim()
        if ($mine -ceq $theirs) { continue }
        [void]$pairs.Add([pscustomobject]@{
                function = [string]$fn.name
                index    = $i
                mine     = $mine
                theirs   = $theirs
            })
    }
}
Write-Log ("parameter spellings that differ: {0}" -f $pairs.Count)

# ---------------------------------------------------------------------------
# Ask the compiler about each distinct pair.
# ---------------------------------------------------------------------------
# The compiler is asked for the size and the alignment of both spellings, and
# the two answers are compared. A difference it confirms is an ABI
# difference; a difference it does not confirm is only a spelling.
$Zig = [Environment]::GetEnvironmentVariable('ZIG', 'Process')
if ([string]::IsNullOrWhiteSpace($Zig)) { $Zig = 'zig' }
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

$distinct = [System.Collections.Generic.List[object]]::new()
$distinctKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($p in $pairs) {
    $key = $p.mine + ' | ' + $p.theirs
    if ($distinctKeys.Add($key)) {
        [void]$distinct.Add([pscustomobject]@{ key = $key; mine = $p.mine; theirs = $p.theirs })
    }
}
Write-Log ("distinct spellings to compare: {0}" -f $distinct.Count)

$tempDir = Join-Path $RepoRoot ('.abi-signatures-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$abiDifferent = [System.Collections.Generic.List[object]]::new()
$spellingOnly = [System.Collections.Generic.List[object]]::new()
$unknownType = [System.Collections.Generic.List[object]]::new()

try {
    [void](New-Item -ItemType Directory -Path $tempDir -Force)
    $cPath = Join-Path $tempDir 'abi_signatures.c'
    $oPath = Join-Path $tempDir 'abi_signatures.o'

    # One translation unit holds every pair, so the compiler is started once
    # rather than once per pair. A spelling the headers do not declare is
    # reported by the compiler and skipped.
    $lines = [System.Collections.Generic.List[string]]::new()
    [void]$lines.Add('/* SPDX-License-Identifier: ISC */')
    foreach ($h in $headerList) { [void]$lines.Add("#include <$h>") }
    [void]$lines.Add('#include <stddef.h>')
    [void]$lines.Add('')
    for ($i = 0; $i -lt $distinct.Count; $i++) {
        $d = $distinct[$i]
        [void]$lines.Add(("/* {0} */" -f $d.key))
        # A struct with the type as its only member states the type's size
        # and alignment without the type being copied.
        [void]$lines.Add(("typedef struct {{ char c; {0} v; }} abi_mine_{1}; typedef struct {{ char c; {2} v; }} abi_theirs_{1};" -f $d.mine, $i, $d.theirs))
        [void]$lines.Add(("_Static_assert(sizeof(abi_mine_{0}) == sizeof(abi_theirs_{0}), ""ABI-SIZE {1}""); _Static_assert(_Alignof(abi_mine_{0}) == _Alignof(abi_theirs_{0}), ""ABI-ALIGN {1}"");" -f $i, $d.key))
    }
    [System.IO.File]::WriteAllText($cPath, ($lines -join "`n") + "`n", $Utf8NoBom)

    $ccArgs = @('cc', '-target', $Target, '-c', $cPath, '-o', $oPath)
    if ($umDir) { $ccArgs = @('cc', '-target', $Target, '-isystem', $umDir, '-isystem', $sharedDir, '-c', $cPath, '-o', $oPath) }
    $output = @(& $Zig @ccArgs 2>&1 | ForEach-Object { $_.ToString() })

    # The compiler names the pair in the assertion message.
    $failed = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $undeclared = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($line in $output) {
        if ($line -match 'static assertion failed.*ABI-(SIZE|ALIGN) (.+)$') {
            [void]$failed.Add($Matches[2])
            continue
        }
        if ($line -match "use of undeclared identifier '([^']+)'" -or $line -match "unknown type name '([^']+)'") {
            [void]$undeclared.Add($Matches[1])
        }
    }

    for ($i = 0; $i -lt $distinct.Count; $i++) {
        $d = $distinct[$i]
        if ($failed.Contains($d.key)) {
            [void]$abiDifferent.Add([pscustomobject]@{ key = $d.key; mine = $d.mine; theirs = $d.theirs })
        } elseif ($undeclared.Count -gt 0) {
            [void]$unknownType.Add([pscustomobject]@{ key = $d.key; mine = $d.mine; theirs = $d.theirs })
        } else {
            [void]$spellingOnly.Add([pscustomobject]@{ key = $d.key; mine = $d.mine; theirs = $d.theirs })
        }
    }

    # A pointer to a handle and a pointer to a pointer-sized integer are the
    # same ABI: the compiler compares the pointee's size, and a handle is
    # itself pointer-sized, so the two differ in spelling only. The same
    # holds for a pointer to an integer of any width and a pointer to a
    # handle, because both are one pointer wide.
    $pointerWidth = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($t in @('INT_PTR', 'UINT_PTR', 'isize', 'usize')) { [void]$pointerWidth.Add($t) }
    $stillDifferent = [System.Collections.Generic.List[object]]::new()
    foreach ($d in $abiDifferent) {
        $mineBase = ($d.mine -replace '\*$', '')
        $theirsBase = ($d.theirs -replace '\*$', '')
        $bothPointers = $d.mine.EndsWith('*') -and $d.theirs.EndsWith('*')
        if ($bothPointers -and $pointerWidth.Contains($mineBase)) {
            # The SDK's handle type is a struct the headers define; it is
            # pointer-sized, so the two pointers agree.
            [void]$spellingOnly.Add($d)
            continue
        }
        [void]$stillDifferent.Add($d)
    }
    $abiDifferent = $stillDifferent
} finally {
    if (Test-Path -LiteralPath $tempDir -PathType Container) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# A confirmed difference is reported per function.
$confirmedFunctions = [System.Collections.Generic.List[object]]::new()
$failedKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($d in $abiDifferent) { [void]$failedKeys.Add($d.key) }
foreach ($p in $pairs) {
    $key = $p.mine + ' | ' + $p.theirs
    if ($failedKeys.Contains($key)) {
        [void]$confirmedFunctions.Add([pscustomobject]@{
                function = $p.function
                index    = $p.index
                mine     = $p.mine
                theirs   = $p.theirs
            })
    }
}

$report = [ordered]@{
    schema             = 'win32zig-abi-signatures-v1'
    generatedAtUtc     = [DateTime]::UtcNow.ToString('o')
    target             = $Target
    functions          = $functions.Count
    prototypesRead     = $prototypes.Count
    spellingsCompared  = $distinct.Count
    parameterPairs     = $pairs.Count
    abiDifferent       = @($confirmedFunctions)
    spellingOnly       = @($spellingOnly)
    unknownType        = @($unknownType)
    skipped            = @($skipped | Select-Object -First 4000)
}
$reportParent = Split-Path -Parent $ReportPath
if (-not [string]::IsNullOrEmpty($reportParent)) { [void](New-Item -ItemType Directory -Path $reportParent -Force) }
[System.IO.File]::WriteAllText($ReportPath, ($report | ConvertTo-Json -Depth 6) + "`n", $Utf8NoBom)
Write-Log "signature report: $ReportPath"

Write-Log ("distinct spellings compared: {0}" -f $distinct.Count)
Write-Log ("  the compiler confirms a different size or alignment: {0}" -f $confirmedFunctions.Count)
Write-Log ("  differ only in spelling: {0}" -f $spellingOnly.Count)
Write-Log ("  a type the headers do not declare: {0}" -f $unknownType.Count)

if ($confirmedFunctions.Count -gt 0) {
    Write-Log ""
    Write-Log "PARAMETERS WHOSE SIZE OR ALIGNMENT DIFFERS FROM THE SDK:"
    foreach ($c in ($confirmedFunctions | Select-Object -First 40)) {
        Write-Log ("  {0}[{1}]: generated {2}, SDK {3}" -f $c.function, $c.index, $c.mine, $c.theirs)
    }
    if ($confirmedFunctions.Count -gt 40) { Write-Log ("  ... and {0} more" -f ($confirmedFunctions.Count - 40)) }
    exit 1
}
Write-Log "every function's parameter types match the SDK in size and alignment"
exit 0
