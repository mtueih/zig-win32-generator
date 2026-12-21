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

    # Optional override. The default is the locked package floor, so the
    # pipeline and the tests cannot drift away from lock.json.
    [string]$MinimumZigVersion,

    [string]$IrDir,

    [string]$LockPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'lock.json')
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

    # Windows scanners can briefly hold newly created files. Rename is
    # atomic when it succeeds; retry the same operation instead of copying
    # (which would not be atomic and could leave a partial package).
    function Move-WithRetry {
        param([string]$From, [string]$To)
        $last = $null
        for ($attempt = 0; $attempt -lt 8; $attempt++) {
            try {
                [System.IO.Directory]::Move($From, $To)
                return
            } catch {
                $last = $_
                Start-Sleep -Milliseconds 150
            }
        }
        throw $last
    }

    if ([System.IO.Directory]::Exists($OutputPath)) {
        $parent = [System.IO.Path]::GetDirectoryName($OutputPath)
        $leaf = [System.IO.Path]::GetFileName($OutputPath)
        $backupPath = Join-Path $parent ("$leaf.backup-" + [guid]::NewGuid().ToString('N'))
        Move-WithRetry -From $OutputPath -To $backupPath
        try {
            Move-WithRetry -From $StagingPath -To $OutputPath
        } catch {
            if ([System.IO.Directory]::Exists($backupPath) -and -not [System.IO.Directory]::Exists($OutputPath)) {
                Move-WithRetry -From $backupPath -To $OutputPath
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
    Move-WithRetry -From $StagingPath -To $OutputPath
}

function Get-GeneratorCommit {
    <#
    .SYNOPSIS
    Returns the commit of the generator that produced the package.
    #>
    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    try {
        $head = & git -C $repositoryRoot rev-parse HEAD 2>$null
        if ($LASTEXITCODE -eq 0 -and $head -match '^[0-9a-f]{40}$') {
            return $head
        }
    } catch {
        # A source tree without git is not an error: the provenance field is
        # then simply unknown.
    }
    return 'unknown'
}

function Get-IrHash {
    <#
    .SYNOPSIS
    Returns the SHA-256 of an IR file, or 'unknown' when it is not available.
    #>
    param(
        [string]$IrDir,
        [string]$Name
    )
    if ([string]::IsNullOrWhiteSpace($IrDir)) { return 'unknown' }
    $path = Join-Path $IrDir $Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return 'unknown' }
    return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
}

if ($Name -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
    throw "invalid package name '$Name': expected a Zig identifier"
}
$versionPattern = '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$'
if ($Version -notmatch $versionPattern) {
    throw "invalid package version '$Version': expected semantic version"
}
if ($Fingerprint -notmatch '^(?:0[xX][0-9A-Fa-f]+|[0-9]+)$') {
    throw "invalid fingerprint '$Fingerprint': expected a decimal or 0x hexadecimal integer literal"
}
$fingerprintLiteral = $Fingerprint -replace '^0X', '0x'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$lock = & (Join-Path $PSScriptRoot 'Get-Lock.ps1') -Path $LockPath
$metadataVersion = [string]$lock.Win32metadataVersion
$nupkgSha256 = [string]$lock.Win32metadataNupkgSha256
$zigVersion = [string]$lock.ZigVersion
$packageFloor = if ([string]::IsNullOrWhiteSpace($MinimumZigVersion)) {
    [string]$lock.PackageMinimumZigVersion
} else {
    $MinimumZigVersion
}
if ($packageFloor -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$') {
    throw "invalid minimum Zig version '$packageFloor': expected semantic version"
}
$packageFloorRelease = ($packageFloor -split '-')[0]
$anchorRelease = ($zigVersion -split '-')[0]
if ([version]$packageFloorRelease -gt [version]$anchorRelease) {
    throw "minimum Zig version '$packageFloor' is newer than the locked anchor '$zigVersion'"
}
if ($Version -ne [string]$lock.BindingVersion) {
    throw "Version '$Version' does not match binding_version '$($lock.BindingVersion)' in lock.json"
}
$licensePath = Join-Path $repositoryRoot 'LICENSE'
if (-not [System.IO.File]::Exists($licensePath)) {
    throw "repository LICENSE not found: $licensePath"
}
$noticesPath = Join-Path $repositoryRoot 'THIRD-PARTY-NOTICES.md'
if (-not [System.IO.File]::Exists($noticesPath)) {
    throw "repository THIRD-PARTY-NOTICES.md not found: $noticesPath"
}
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
    $buildText = Render-Template -Path $buildTemplatePath -Tokens @{
        NAME                = $Name
        MINIMUM_ZIG_VERSION = $packageFloor
    }
    $zonText = Render-Template -Path $zonTemplatePath -Tokens @{
        NAME                = $Name
        VERSION             = $Version
        FINGERPRINT         = $fingerprintLiteral
        MINIMUM_ZIG_VERSION = $packageFloor
    }
    [System.IO.File]::WriteAllText((Join-Path $stagingPath 'build.zig'), $buildText, $encoding)
    [System.IO.File]::WriteAllText((Join-Path $stagingPath 'build.zig.zon'), $zonText, $encoding)

    # Provenance: a downstream consumer has to be able to tell which generator
    # commit and which IR produced the package, not only which metadata
    # release it was derived from.
    $provenance = [ordered]@{
        bindingVersion = $Version
        metadataVersion = $metadataVersion
        zigVersion = $zigVersion
        nupkgSha256 = $nupkgSha256
        irSchemaVersion = 2
        generatorCommit = Get-GeneratorCommit
        irManifestSha256 = Get-IrHash -IrDir $IrDir -Name 'manifest.json'
        irRecordsSha256 = Get-IrHash -IrDir $IrDir -Name 'records.jsonl'
    }
    $manifestText = (($provenance | ConvertTo-Json -Depth 3) -replace "`r`n?", "`n") + "`n"
    [System.IO.File]::WriteAllText((Join-Path $stagingPath 'win32-manifest.json'), $manifestText, $encoding)
    [System.IO.File]::Copy($licensePath, (Join-Path $stagingPath 'LICENSE'), $false)
    [System.IO.File]::Copy($noticesPath, (Join-Path $stagingPath 'THIRD-PARTY-NOTICES.md'), $false)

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
