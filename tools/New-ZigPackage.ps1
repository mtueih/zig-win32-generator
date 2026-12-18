# SPDX-License-Identifier: ISC
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$LibraryDir,

    [Parameter(Mandatory = $true)]
    [string]$OutputDir,

    [Parameter(Mandatory = $true)]
    [string]$Name,

    [Parameter(Mandatory = $true)]
    [string]$Version,

    [Parameter(Mandatory = $true)]
    [string]$Fingerprint,

    [Parameter(Mandatory = $true)]
    [string]$MinimumZigVersion
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Render-Template {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][hashtable]$Tokens
    )

    $text = [System.IO.File]::ReadAllText($Path)
    $text = $text.Replace("`r`n", "`n").Replace("`r", "`n")
    foreach ($key in $Tokens.Keys) {
        $placeholder = "{{$key}}"
        if (-not $text.Contains($placeholder)) {
            throw "template '$Path' is missing placeholder $placeholder"
        }
        $text = $text.Replace($placeholder, [string]$Tokens[$key])
    }
    if ($text -match '\{\{[A-Za-z0-9_]+\}\}') {
        throw "template '$Path' has an unresolved placeholder"
    }
    if (-not $text.EndsWith("`n")) { $text += "`n" }
    return $text
}

function Replace-OutputDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$StagingPath,
        [Parameter(Mandatory = $true)][string]$OutputPath
    )

    if ([System.IO.Directory]::Exists($OutputPath)) {
        $parent = [System.IO.Path]::GetDirectoryName($OutputPath)
        $leaf = [System.IO.Path]::GetFileName($OutputPath)
        $backupPath = Join-Path $parent ("$leaf.backup-" + [guid]::NewGuid().ToString('N'))
        [System.IO.Directory]::Move($OutputPath, $backupPath)
        try {
            [System.IO.Directory]::Move($StagingPath, $OutputPath)
        } catch {
            if ([System.IO.Directory]::Exists($backupPath) -and -not [System.IO.Directory]::Exists($OutputPath)) {
                [System.IO.Directory]::Move($backupPath, $OutputPath)
            }
            throw
        }
        try {
            [System.IO.Directory]::Delete($backupPath, $true)
        } catch {
            [Console]::Error.WriteLine("warning: could not remove replaced output backup '$backupPath': $($_.Exception.Message)")
        }
        return
    }

    if ([System.IO.File]::Exists($OutputPath)) {
        throw "OutputDir '$OutputPath' exists and is not a directory"
    }
    [System.IO.Directory]::Move($StagingPath, $OutputPath)
}

if ($Name -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
    throw "invalid package name '$Name': expected a Zig identifier"
}
$versionPattern = '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$'
if ($Version -notmatch $versionPattern) {
    throw "invalid package version '$Version': expected semantic version"
}
if ($MinimumZigVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$') {
    throw "invalid minimum Zig version '$MinimumZigVersion': expected semantic version"
}
if ($Fingerprint -notmatch '^(?:0[xX][0-9A-Fa-f]+|[0-9]+)$') {
    throw "invalid fingerprint '$Fingerprint': expected a decimal or 0x hexadecimal integer literal"
}
$fingerprintLiteral = $Fingerprint -replace '^0X', '0x'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$buildTemplatePath = Join-Path $repositoryRoot (Join-Path 'packaging' 'build.zig')
$zonTemplatePath = Join-Path $repositoryRoot (Join-Path 'packaging' 'build.zig.zon.in')
foreach ($templatePath in @($buildTemplatePath, $zonTemplatePath)) {
    if (-not [System.IO.File]::Exists($templatePath)) {
        throw "packaging template not found: $templatePath"
    }
}

$libraryPath = [System.IO.Path]::GetFullPath($LibraryDir)
if (-not [System.IO.Directory]::Exists($libraryPath)) {
    throw "LibraryDir not found: $libraryPath"
}
$sourcePath = Join-Path $libraryPath 'src'
if (-not [System.IO.Directory]::Exists($sourcePath)) {
    throw "LibraryDir is missing its src tree: $libraryPath"
}
if (-not [System.IO.File]::Exists((Join-Path $sourcePath 'root.zig'))) {
    throw "LibraryDir is missing src/root.zig: $libraryPath"
}

$outputPath = [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath($OutputDir))
$outputLeaf = [System.IO.Path]::GetFileName($outputPath)
if ([string]::IsNullOrEmpty($outputLeaf)) {
    throw "invalid OutputDir '$OutputDir': expected a directory path, not a volume root"
}
if ([System.IO.File]::Exists($outputPath)) {
    throw "OutputDir '$outputPath' exists and is not a directory"
}
$outputParent = [System.IO.Path]::GetDirectoryName($outputPath)
[void][System.IO.Directory]::CreateDirectory($outputParent)

$stagingPath = Join-Path $outputParent ("$outputLeaf.staging-" + [guid]::NewGuid().ToString('N'))
$sourcePrefix = [System.IO.Path]::GetFullPath($sourcePath).TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
if ($outputPath.StartsWith($sourcePrefix, [System.StringComparison]::OrdinalIgnoreCase) -or
    $stagingPath.StartsWith($sourcePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "OutputDir must not be inside LibraryDir/src"
}
[void][System.IO.Directory]::CreateDirectory($stagingPath)

$encoding = [System.Text.UTF8Encoding]::new($false)
try {
    $buildText = Render-Template -Path $buildTemplatePath -Tokens @{ NAME = $Name }
    $zonText = Render-Template -Path $zonTemplatePath -Tokens @{
        NAME                = $Name
        VERSION             = $Version
        FINGERPRINT         = $fingerprintLiteral
        MINIMUM_ZIG_VERSION = $MinimumZigVersion
    }
    [System.IO.File]::WriteAllText((Join-Path $stagingPath 'build.zig'), $buildText, $encoding)
    [System.IO.File]::WriteAllText((Join-Path $stagingPath 'build.zig.zon'), $zonText, $encoding)

    $stagingSource = Join-Path $stagingPath 'src'
    [void][System.IO.Directory]::CreateDirectory($stagingSource)
    foreach ($directory in [System.IO.Directory]::EnumerateDirectories($sourcePath, '*', [System.IO.SearchOption]::AllDirectories)) {
        $relative = $directory.Substring($sourcePrefix.Length)
        [void][System.IO.Directory]::CreateDirectory((Join-Path $stagingSource $relative))
    }
    foreach ($file in [System.IO.Directory]::EnumerateFiles($sourcePath, '*', [System.IO.SearchOption]::AllDirectories)) {
        $relative = $file.Substring($sourcePrefix.Length)
        $destination = Join-Path $stagingSource $relative
        $parent = [System.IO.Path]::GetDirectoryName($destination)
        if (-not [string]::IsNullOrEmpty($parent)) {
            [void][System.IO.Directory]::CreateDirectory($parent)
        }
        [System.IO.File]::Copy($file, $destination, $false)
    }

    Replace-OutputDirectory -StagingPath $stagingPath -OutputPath $outputPath
    Write-Output $outputPath
} finally {
    if ([System.IO.Directory]::Exists($stagingPath)) {
        [System.IO.Directory]::Delete($stagingPath, $true)
    }
}
