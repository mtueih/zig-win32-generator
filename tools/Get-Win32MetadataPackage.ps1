# SPDX-License-Identifier: ISC
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Version,

    [Parameter(Mandatory = $true)]
    [string]$NupkgSha256,

    [string]$CacheDir = (Join-Path (Split-Path -Parent $PSScriptRoot) (Join-Path '.cache' 'win32metadata'))
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$versionPattern = '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$'
if ($Version -notmatch $versionPattern) {
    throw "invalid version '$Version': expected major.minor.patch with an optional prerelease suffix"
}
if ($NupkgSha256 -notmatch '^[0-9A-Fa-f]{64}$') {
    throw "invalid nupkg SHA-256 '$NupkgSha256': expected 64 hexadecimal characters"
}

$expectedHash = $NupkgSha256.ToLowerInvariant()
$releaseTag = "v$Version"
$nupkgName = "Microsoft.Windows.SDK.Win32Metadata.$Version.nupkg"
$nupkgUrl = "https://github.com/microsoft/win32metadata/releases/download/$releaseTag/$nupkgName"

$cachePath = [System.IO.Path]::GetFullPath($CacheDir)
[void][System.IO.Directory]::CreateDirectory($cachePath)
$nupkgPath = Join-Path $cachePath $nupkgName

function Get-Sha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

if ([System.IO.File]::Exists($nupkgPath)) {
    $existingHash = Get-Sha256 -Path $nupkgPath
    if ($existingHash -ne $expectedHash) {
        throw "sha256 mismatch for existing $nupkgName`: expected $expectedHash, got $existingHash; the file was left untouched"
    }
    Write-Verbose "reusing verified $nupkgName at $nupkgPath"
    Write-Output $nupkgPath
    return
}

$tempPath = Join-Path $cachePath ("$nupkgName.download-" + [guid]::NewGuid().ToString('N') + '.tmp')
try {
    Invoke-WebRequest -Uri $nupkgUrl -OutFile $tempPath -ErrorAction Stop
    $downloadHash = Get-Sha256 -Path $tempPath
    if ($downloadHash -ne $expectedHash) {
        throw "downloaded nupkg sha256 mismatch`: expected $expectedHash, got $downloadHash"
    }

    # Same-directory move is atomic on the target volume and never overwrites an
    # existing file (a concurrent creator keeps its file and this call fails).
    [System.IO.File]::Move($tempPath, $nupkgPath)
    Write-Verbose "downloaded and verified $nupkgName to $nupkgPath"
    Write-Output $nupkgPath
} finally {
    if ([System.IO.File]::Exists($tempPath)) {
        [System.IO.File]::Delete($tempPath)
    }
}
