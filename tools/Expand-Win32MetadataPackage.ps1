# SPDX-License-Identifier: ISC
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$NupkgPath,

    [Parameter(Mandatory = $true)]
    [string]$OutputDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Get-Sha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-SafeEntryPath {
    param(
        [Parameter(Mandatory = $true)][string]$FullName,
        [Parameter(Mandatory = $true)][string]$StagingPath
    )

    $normalized = $FullName.Replace('\', '/')
    if ($normalized.StartsWith('/') -or $normalized -match '^[A-Za-z]:' -or [System.IO.Path]::IsPathRooted($normalized)) {
        throw "unsafe rooted zip entry path '$FullName'"
    }

    $segments = @($normalized -split '/' | Where-Object { $_ -ne '' -and $_ -ne '.' })
    if ($segments.Count -eq 0) {
        throw "unsafe empty zip entry path '$FullName'"
    }
    foreach ($segment in $segments) {
        if ($segment -eq '..') {
            throw "unsafe traversal in zip entry path '$FullName'"
        }
        if ($segment.Contains(':')) {
            throw "unsafe colon in zip entry path '$FullName'"
        }
    }

    $relativePath = $segments -join '/'
    $destination = [System.IO.Path]::GetFullPath((Join-Path $StagingPath ($segments -join [System.IO.Path]::DirectorySeparatorChar)))
    $root = [System.IO.Path]::GetFullPath($StagingPath).TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
    if (-not $destination.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "zip entry '$FullName' escapes the staging directory"
    }

    return [pscustomobject]@{
        RelativePath = $relativePath
        Destination  = $destination
    }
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

$archivePath = [System.IO.Path]::GetFullPath($NupkgPath)
if (-not [System.IO.File]::Exists($archivePath)) {
    throw "nupkg not found: $archivePath"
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
[void][System.IO.Directory]::CreateDirectory($stagingPath)

Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop

try {
    $archive = $null
    $manifestEntries = [System.Collections.Generic.List[object]]::new()
    $seenPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    try {
        $archive = [System.IO.Compression.ZipFile]::OpenRead($archivePath)
        foreach ($entry in $archive.Entries) {
            $entryName = $entry.FullName.Replace('\', '/').Split('/')[-1]
            if (-not $entryName.EndsWith('.winmd', [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }
            $safe = Get-SafeEntryPath -FullName $entry.FullName -StagingPath $stagingPath
            if (-not $seenPaths.Add($safe.RelativePath)) {
                throw "duplicate normalized winmd destination '$($safe.RelativePath)' in $archivePath"
            }
            $parent = [System.IO.Path]::GetDirectoryName($safe.Destination)
            if (-not [string]::IsNullOrEmpty($parent)) {
                [void][System.IO.Directory]::CreateDirectory($parent)
            }
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $safe.Destination, $false)
            [void]$manifestEntries.Add([pscustomobject]([ordered]@{
                path   = $safe.RelativePath
                size   = [long]([System.IO.FileInfo]::new($safe.Destination).Length)
                sha256 = Get-Sha256 -Path $safe.Destination
            }))
        }
    } finally {
        if ($null -ne $archive) { $archive.Dispose() }
    }

    if ($manifestEntries.Count -eq 0) {
        throw "no .winmd entries found in $archivePath"
    }

    $sortedEntries = @($manifestEntries | Sort-Object -Property path -CaseSensitive)
    $manifestJson = ConvertTo-Json -InputObject ([ordered]@{ assemblies = @($sortedEntries) }) -Depth 5
    $manifestPath = Join-Path $stagingPath 'assemblies.json'
    [System.IO.File]::WriteAllText(
        $manifestPath,
        $manifestJson + "`n",
        [System.Text.UTF8Encoding]::new($false))

    Replace-OutputDirectory -StagingPath $stagingPath -OutputPath $outputPath
    Write-Output (Join-Path $outputPath 'assemblies.json')
} finally {
    if ([System.IO.Directory]::Exists($stagingPath)) {
        [System.IO.Directory]::Delete($stagingPath, $true)
    }
}
