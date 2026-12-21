#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Reads a Windows SDK header and reports the prototypes of the named functions.

.DESCRIPTION
The ABI check compares a generated function's signature with the SDK's. The
comparison has to be made on the properties the ABI depends on — the size and
the alignment of every parameter, and the number of parameters — because C
type identity is stricter than that: `LONG` and `int` are the same 32-bit
signed integer, and `PSTR` and `LPCSTR` differ only in constness, yet C
treats them as different types.

This tool extracts the SDK's own prototype text for a list of functions, so
the check can compare the two spellings on their ABI properties rather than
on their names.

The output is JSON Lines: one object per function that was found, with the
parameter list split into types.

.EXAMPLE
pwsh -NoProfile -File tools/Get-SdkPrototypes.ps1 `
  -HeaderDir 'C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0\um' `
  -FunctionName CreateFileA -FunctionName WriteFile
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$HeaderDir,
    [Parameter(Mandatory = $true)][string[]]$FunctionName,
    [string[]]$IncludeDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $HeaderDir -PathType Container)) {
    throw "header directory not found: $HeaderDir"
}

# The headers are searched in the order given, so the same header set the
# ABI check uses produces the same prototype.
$dirs = @($HeaderDir)
if ($IncludeDir) { $dirs += $IncludeDir }

$wanted = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($n in $FunctionName) { [void]$wanted.Add($n) }

# A prototype looks like this in the SDK headers:
#
#   WINBASEAPI
#   BOOL
#   WINAPI
#   WriteFile(
#       _In_ HANDLE hFile,
#       _Out_ LPDWORD lpNumberOfBytesWritten,
#       _In_opt_ LPOVERLAPPED lpOverlapped
#       );
#
# The return type is on the line before the convention, which is on the line
# before the name.
$prototype = [regex]::new(
    '(?<ret>[A-Za-z_][A-Za-z0-9_ \t\*]*)\r?\n[ \t]*(?<conv>__stdcall|__cdecl|WINAPI|WINAPIV|APIENTRY|__fastcall|__thiscall)?[ \t]*\r?\n[ \t]*(?<name>[A-Za-z_][A-Za-z0-9_]*)[ \t]*\((?<params>[^;{]*)\)[ \t]*;',
    [System.Text.RegularExpressions.RegexOptions]::Multiline)

# A parameter is `<type> <name>` or just `<type>`, possibly with a SAL
# annotation in front of it.
$paramPattern = [regex]::new('^(?<type>[^()]+?)(?<name>[A-Za-z_][A-Za-z0-9_]*)?$')

function Split-Parameter {
    param([string]$Text)
    $t = $Text.Trim()
    if ($t -eq '' -or $t -eq 'void') { return $null }
    # A SAL annotation such as `_In_` or `_Out_opt_` precedes the type.
    while ($t -match '^_[A-Za-z_]+_[ \t]+') { $t = $t -replace '^_[A-Za-z_]+_[ \t]+', '' }
    $t = $t.Trim()
    if ($t -eq '' -or $t -eq 'void') { return $null }
    # The name is the last identifier, when the type does not end in a
    # pointer or an array.
    if ($t -notmatch '\*|\[|>$') {
        $m = [regex]::Match($t, '^(?<type>.+?)[ \t]+(?<name>[A-Za-z_][A-Za-z0-9_]*)$')
        if ($m.Success) { return @{ type = $m.Groups['type'].Value.Trim(); name = $m.Groups['name'].Value } }
    }
    # A pointer type is written `<type> *<name>`, `<type> * <name>` or
    # `<type>*<name>`. The name is the identifier after the last star.
    $m = [regex]::Match($t, '^(?<type>[A-Za-z_][A-Za-z0-9_ ]*?)[ \t]*\*[ \t]*(?<name>[A-Za-z_][A-Za-z0-9_]*)?$')
    if ($m.Success) {
        $type = ($m.Groups['type'].Value -replace '\s+', ' ').Trim()
        $name = $m.Groups['name'].Value
        if ($type -eq '') { $type = 'void' }
        return @{ type = $type + '*'; name = $name }
    }
    # A pointer written without a name, such as `VOID *`.
    $m = [regex]::Match($t, '^(?<type>[A-Za-z_][A-Za-z0-9_ ]*?)[ \t]*\*$')
    if ($m.Success) {
        $type = ($m.Groups['type'].Value -replace '\s+', ' ').Trim()
        if ($type -eq '') { $type = 'void' }
        return @{ type = $type + '*'; name = '' }
    }
    return @{ type = $t; name = '' }
}

$found = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$results = [System.Collections.Generic.List[object]]::new()

foreach ($dir in $dirs) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
    foreach ($file in (Get-ChildItem -LiteralPath $dir -Filter '*.h' -File -ErrorAction SilentlyContinue)) {
        if ($found.Count -ge $wanted.Count) { break }
        $text = $null
        try { $text = [System.IO.File]::ReadAllText($file.FullName) } catch { continue }
        if (-not $text.Contains('(')) { continue }
        foreach ($m in $prototype.Matches($text)) {
            $name = $m.Groups['name'].Value
            if (-not $wanted.Contains($name)) { continue }
            if ($found.Contains($name)) { continue }
            [void]$found.Add($name)

            $paramText = $m.Groups['params'].Value
            $params = [System.Collections.Generic.List[object]]::new()
            if ($paramText.Trim() -ne '' -and $paramText.Trim() -ne 'void') {
                foreach ($raw in ($paramText -split ',')) {
                    $p = Split-Parameter $raw
                    if ($null -ne $p) { [void]$params.Add($p) }
                }
            }
            [void]$results.Add([pscustomobject]@{
                    name       = $name
                    returnType = ($m.Groups['ret'].Value -replace '\s+', ' ').Trim()
                    convention = $m.Groups['conv'].Value
                    parameters = @($params)
                    header     = $file.Name
                })
        }
    }
}

$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
foreach ($r in $results) {
    # The output goes through the pipeline, so a caller that invokes this
    # script can capture it.
    Write-Output ($r | ConvertTo-Json -Depth 6 -Compress)
}

# A function the headers do not declare is reported on stderr, so a caller
# can tell "not found" from "found and checked".
foreach ($n in $wanted) {
    if (-not $found.Contains($n)) {
        [Console]::Error.WriteLine("not found in the header set: $n")
    }
}
