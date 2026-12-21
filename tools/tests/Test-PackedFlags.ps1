#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
[CmdletBinding()]
param(
    [string]$BindingsDir = (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'zig-out/package/src/win32')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $BindingsDir -PathType Container)) {
    throw "bindings directory not found: $BindingsDir"
}

$packed = 0
$toInt = 0
$fromInt = 0
$unionWith = 0
$contains = 0
foreach ($file in Get-ChildItem -LiteralPath $BindingsDir -Recurse -File -Filter '*.zig') {
    $text = [System.IO.File]::ReadAllText($file.FullName)
    $packed += [regex]::Matches($text, 'packed struct\(u(?:8|16|32|64)\)\s*\{').Count
    $toInt += [regex]::Matches($text, 'pub fn toInt\(self: @This\(\)\)').Count
    $fromInt += [regex]::Matches($text, 'pub fn fromInt\(value: u(?:8|16|32|64)\)').Count
    $unionWith += [regex]::Matches($text, 'pub fn unionWith\(self: @This\(\), other: @This\(\)\)').Count
    $contains += [regex]::Matches($text, 'pub fn contains\(self: @This\(\), flags: @This\(\)\)').Count
}

if ($packed -eq 0) { throw 'no packed Flags projections found' }
if ($toInt -ne $packed) { throw "toInt helper count $toInt does not match packed count $packed" }
if ($fromInt -ne $packed) { throw "fromInt helper count $fromInt does not match packed count $packed" }
if ($unionWith -ne $packed) { throw "unionWith helper count $unionWith does not match packed count $packed" }
if ($contains -ne $packed) { throw "contains helper count $contains does not match packed count $packed" }

Write-Output "PASS packed Flags contract: $packed projections have all four helpers"
