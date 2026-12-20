[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$PackageDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$packagePath = [System.IO.Path]::GetFullPath($PackageDir)
if (-not [System.IO.Directory]::Exists($packagePath)) {
    throw "package directory not found: $packagePath"
}

$expectedRootEntries = @('LICENSE', 'THIRD-PARTY-NOTICES.md', 'build.zig', 'build.zig.zon', 'src', 'win32-manifest.json')
$actualRootEntries = @(Get-ChildItem -LiteralPath $packagePath -Force | ForEach-Object Name | Sort-Object -CaseSensitive)
$expectedSorted = @($expectedRootEntries | Sort-Object -CaseSensitive)
if (($actualRootEntries -join '|') -cne ($expectedSorted -join '|')) {
    throw "unexpected package root entries: $($actualRootEntries -join ', ')"
}

$srcPath = Join-Path $packagePath 'src'
if (-not [System.IO.Directory]::Exists($srcPath)) {
    throw 'package is missing src/'
}

$cacheDirectoryNames = @('.zig-cache', '.cache', 'b', 'h', 'o', 'tmp', 'z')
$badFiles = [System.Collections.Generic.List[string]]::new()
$sourceCount = 0
foreach ($entry in Get-ChildItem -LiteralPath $packagePath -Recurse -Force) {
    $relative = [System.IO.Path]::GetRelativePath($packagePath, $entry.FullName).Replace('\', '/')
    if (($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        $badFiles.Add("$relative (reparse point)")
        continue
    }
    if ($entry.PSIsContainer) {
        if ($entry.Name -in $cacheDirectoryNames) { $badFiles.Add("$relative (cache directory)") }
        continue
    }

    if ($relative.StartsWith('src/', [System.StringComparison]::Ordinal)) {
        if (-not $entry.Name.EndsWith('.zig', [System.StringComparison]::Ordinal)) {
            $badFiles.Add($relative)
        } else {
            $sourceCount++
        }
    }
    if ($entry.Name -match '^_runtime_test\.' -or
        $entry.Extension -in @('.pdb', '.exe', '.obj', '.o', '.tmp') -or
        $entry.Name -match '\.(?:tmp|temp)$') {
        $badFiles.Add($relative)
    }
}
if ($sourceCount -eq 0) { throw 'package src/ contains no Zig source files' }
if ($badFiles.Count -gt 0) {
    throw "package contains build/test residue: $($badFiles -join ', ')"
}

$manifestPath = Join-Path $packagePath 'win32-manifest.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$expectedManifestKeys = @(
    'bindingVersion', 'metadataVersion', 'zigVersion', 'nupkgSha256', 'irSchemaVersion',
    'generatorCommit', 'irManifestSha256', 'irRecordsSha256'
)
$actualManifestKeys = @($manifest.PSObject.Properties.Name)
if (($actualManifestKeys -join '|') -cne ($expectedManifestKeys -join '|')) {
    throw "manifest has unexpected fields: $($actualManifestKeys -join ', ')"
}
if ([string]$manifest.bindingVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$' -or
    [string]$manifest.metadataVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$' -or
    [string]$manifest.zigVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$' -or
    [string]$manifest.nupkgSha256 -notmatch '^[0-9a-f]{64}$' -or
    [int]$manifest.irSchemaVersion -ne 2) {
    throw 'package manifest contains invalid or unsupported version metadata'
}
if ([string]$manifest.generatorCommit -notmatch '^(?:[0-9a-f]{40}|unknown)$') {
    throw "package manifest generatorCommit is not a commit SHA: '$($manifest.generatorCommit)'"
}
foreach ($hashField in @('irManifestSha256', 'irRecordsSha256')) {
    $value = [string]$manifest.$hashField
    if ($value -notmatch '^(?:[0-9a-f]{64}|unknown)$') {
        throw "package manifest $hashField is not a SHA-256: '$value'"
    }
}

Write-Output "package hygiene OK: $($expectedRootEntries.Count) root entries, $sourceCount Zig sources"
