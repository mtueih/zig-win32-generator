#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
<#
.SYNOPSIS
Installs and checks the pinned Windows SDK Win32 metadata package.

.DESCRIPTION
Commands:
  install          Reuse a hash-matching nupkg, or download and verify it, then extract its winmds.
  check-update     Report whether a newer upstream release exists (exit code 2).
  pinned-version   Print the metadata version pinned by this tool.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('install', 'check-update', 'pinned-version')]
    [string]$Command
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$MetadataVersion = '71.0.45-preview'
$NupkgSha256 = 'a41c366df498425d7e0eb0a49f26817f905fc920a81263775375da2dd099e0ca'
$ReleaseTag = "v$MetadataVersion"
$NupkgName = "Microsoft.Windows.SDK.Win32Metadata.$MetadataVersion.nupkg"
$NupkgUrl = "https://github.com/microsoft/win32metadata/releases/download/$ReleaseTag/$NupkgName"
$LatestReleaseUrl = 'https://github.com/microsoft/win32metadata/releases/latest'
$MetadataDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'metadata'
$NupkgPath = Join-Path $MetadataDir $NupkgName

function Test-NupkgHash {
    param([Parameter(Mandatory)][string]$Path)

    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $NupkgSha256
}

function Install-Metadata {
    $null = New-Item -ItemType Directory -Path $MetadataDir -Force

    if (Test-Path -LiteralPath $NupkgPath -PathType Leaf) {
        if (Test-NupkgHash -Path $NupkgPath) {
            Write-Output "using verified $NupkgName"
        } else {
            Write-Output "sha256 mismatch for existing $NupkgName; deleting and downloading again"
            Remove-Item -LiteralPath $NupkgPath -Force
        }
    }

    if (-not (Test-Path -LiteralPath $NupkgPath -PathType Leaf)) {
        $downloadPath = "$NupkgPath.download"
        try {
            Invoke-WebRequest -Uri $NupkgUrl -OutFile $downloadPath
            if (-not (Test-NupkgHash -Path $downloadPath)) {
                $actual = (Get-FileHash -LiteralPath $downloadPath -Algorithm SHA256).Hash
                throw "downloaded nupkg sha256 mismatch: expected $NupkgSha256, got $actual"
            }
            Move-Item -LiteralPath $downloadPath -Destination $NupkgPath -Force
            Write-Output "downloaded and verified $NupkgName"
        } finally {
            if (Test-Path -LiteralPath $downloadPath) {
                Remove-Item -LiteralPath $downloadPath -Force
            }
        }
    }

    $archive = [System.IO.Compression.ZipFile]::OpenRead($NupkgPath)
    try {
        foreach ($entry in $archive.Entries) {
            if (-not $entry.Name.EndsWith('.winmd', [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }
            $destination = Join-Path $MetadataDir $entry.Name
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destination, $true)
            Write-Output "extracted $($entry.Name)"
        }
    } finally {
        $archive.Dispose()
    }
}

function Check-ForUpdate {
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $client = [System.Net.Http.HttpClient]::new($handler)
    try {
        $response = $client.GetAsync($LatestReleaseUrl).GetAwaiter().GetResult()
        try {
            $location = [string]$response.Headers.Location
        } finally {
            $response.Dispose()
        }
    } finally {
        $client.Dispose()
        $handler.Dispose()
    }

    $match = [regex]::Match($location, '/releases/tag/([^/?#]+)')
    if (-not $match.Success) {
        throw "cannot find latest release tag in Location: '$location'"
    }
    $LatestVersion = $match.Groups[1].Value -replace '^v', ''

    Write-Output "pinned: $MetadataVersion"
    Write-Output "latest: $LatestVersion"
    $pinnedNumeric = [version]($MetadataVersion -replace '-.*$', '')
    $latestNumeric = [version]($LatestVersion -replace '-.*$', '')
    if ($latestNumeric -gt $pinnedNumeric) {
        Write-Output 'newer metadata available'
        exit 2
    }
    Write-Output 'up to date'
}

switch ($Command) {
    'install' { Install-Metadata }
    'check-update' { Check-ForUpdate }
    'pinned-version' { Write-Output $MetadataVersion }
    default {
        Write-Error 'usage: pwsh -NoProfile -File tools/win32-sdk-metadata.ps1 <install|check-update|pinned-version>'
        exit 1
    }
}
