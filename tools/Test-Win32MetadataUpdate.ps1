# SPDX-License-Identifier: ISC
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$CurrentVersion,

    [string]$Repository = 'microsoft/win32metadata'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Get-VersionParts {
    param([Parameter(Mandatory = $true)][string]$Value)

    $match = [regex]::Match(
        $Value,
        '^(?:v)?([0-9]+)\.([0-9]+)\.([0-9]+)(?:-([0-9A-Za-z.-]+))?$',
        [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if (-not $match.Success) {
        throw "invalid version '$Value': expected major.minor.patch with an optional prerelease suffix"
    }
    foreach ($groupIndex in 1..3) {
        $numeric = $match.Groups[$groupIndex].Value
        if ($numeric.Length -gt 1 -and $numeric.StartsWith('0')) {
            throw "invalid version '$Value': numeric core identifiers must not have leading zeros"
        }
    }
    if ($match.Groups[4].Success) {
        foreach ($identifier in ($match.Groups[4].Value -split '\.')) {
            if ([string]::IsNullOrEmpty($identifier) -or $identifier -notmatch '^[0-9A-Za-z-]+$' -or
                ($identifier -match '^[0-9]+$' -and $identifier.Length -gt 1 -and $identifier.StartsWith('0'))) {
                throw "invalid version '$Value': malformed prerelease identifier '$identifier'"
            }
        }
    }

    $normalized = "$($match.Groups[1].Value).$($match.Groups[2].Value).$($match.Groups[3].Value)"
    if ($match.Groups[4].Success) {
        $normalized += '-' + $match.Groups[4].Value
    }
    return [pscustomobject]@{
        Major      = [long]$match.Groups[1].Value
        Minor      = [long]$match.Groups[2].Value
        Patch      = [long]$match.Groups[3].Value
        Prerelease = if ($match.Groups[4].Success) { $match.Groups[4].Value } else { $null }
        Normalized = $normalized
    }
}

function Compare-VersionParts {
    param(
        [Parameter(Mandatory = $true)][object]$Left,
        [Parameter(Mandatory = $true)][object]$Right
    )

    foreach ($component in @('Major', 'Minor', 'Patch')) {
        if ($Left.$component -gt $Right.$component) { return 1 }
        if ($Left.$component -lt $Right.$component) { return -1 }
    }
    if ($null -eq $Left.Prerelease -and $null -ne $Right.Prerelease) { return 1 }
    if ($null -ne $Left.Prerelease -and $null -eq $Right.Prerelease) { return -1 }
    if ($null -eq $Left.Prerelease) { return 0 }

    $leftIds = $Left.Prerelease -split '\.'
    $rightIds = $Right.Prerelease -split '\.'
    for ($i = 0; $i -lt [Math]::Min($leftIds.Count, $rightIds.Count); $i++) {
        $a = $leftIds[$i]
        $b = $rightIds[$i]
        $aNumeric = $a -match '^[0-9]+$'
        $bNumeric = $b -match '^[0-9]+$'
        if ($aNumeric -and $bNumeric) {
            # Valid numeric identifiers have no leading zeros; compare without overflow.
            if ($a.Length -ne $b.Length) {
                if ($a.Length -gt $b.Length) { return 1 }
                return -1
            }
            $numericOrder = [string]::CompareOrdinal($a, $b)
            if ($numericOrder -ne 0) { return [Math]::Sign($numericOrder) }
            continue
        }
        if ($aNumeric -ne $bNumeric) {
            if ($aNumeric) { return -1 }
            return 1
        }
        $lexicalOrder = [string]::CompareOrdinal($a, $b)
        if ($lexicalOrder -ne 0) { return [Math]::Sign($lexicalOrder) }
    }
    if ($leftIds.Count -gt $rightIds.Count) { return 1 }
    if ($leftIds.Count -lt $rightIds.Count) { return -1 }
    return 0
}

function Get-NextUri {
    param([AllowNull()][object]$Headers)

    if ($null -eq $Headers) { return $null }
    $link = $null
    foreach ($key in $Headers.Keys) {
        if ([string]$key -ieq 'Link') {
            $value = $Headers[$key]
            if ($value -is [array]) { $value = $value -join ',' }
            $link = [string]$value
        }
    }
    if ([string]::IsNullOrWhiteSpace($link)) { return $null }

    foreach ($match in [regex]::Matches(
        $link,
        '<([^>]+)>\s*;\s*rel\s*=\s*"next"',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
        return $match.Groups[1].Value
    }
    return $null
}

if ($Repository -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
    throw "invalid repository '$Repository': expected owner/name"
}
$currentParts = Get-VersionParts -Value $CurrentVersion

$headers = @{
    Accept                  = 'application/vnd.github+json'
    'X-GitHub-Api-Version' = '2022-11-28'
}
if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_TOKEN)) {
    $headers['Authorization'] = "Bearer $($env:GITHUB_TOKEN)"
}

$releases = [System.Collections.Generic.List[object]]::new()
$visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$nextUri = "https://api.github.com/repos/$Repository/releases?per_page=100"
for ($page = 0; $page -lt 10 -and -not [string]::IsNullOrWhiteSpace($nextUri); $page++) {
    [void]$visited.Add($nextUri)
    $responseHeaders = $null
    $items = Invoke-RestMethod -Uri $nextUri -Headers $headers -Method Get -ResponseHeadersVariable responseHeaders -ErrorAction Stop
    foreach ($item in @($items)) { [void]$releases.Add($item) }

    $following = Get-NextUri -Headers $responseHeaders
    if (-not [string]::IsNullOrWhiteSpace($following) -and $visited.Contains($following)) {
        throw "GitHub pagination loop detected at $following"
    }
    $nextUri = $following
}

$selected = $null
$selectedParts = $null
foreach ($release in $releases) {
    if ($release.draft) { continue }
    $tag = [string]$release.tag_name
    if ([string]::IsNullOrWhiteSpace($tag)) { continue }

    $parts = $null
    try { $parts = Get-VersionParts -Value $tag } catch { continue }

    if ($null -ne $selected) {
        $comparison = Compare-VersionParts -Left $parts -Right $selectedParts
        $isStableTieBreak = $comparison -eq 0 -and
            [string]::IsNullOrEmpty($parts.Prerelease) -and
            -not [string]::IsNullOrEmpty($selectedParts.Prerelease)
        if ($comparison -le 0 -and -not $isStableTieBreak) { continue }
    }
    $selected = $release
    $selectedParts = $parts
}
if ($null -eq $selected) {
    throw "no non-draft release with a numeric version tag found in $Repository"
}

$assetName = "Microsoft.Windows.SDK.Win32Metadata.$($selectedParts.Normalized).nupkg"
$asset = $selected.assets | Where-Object { [string]$_.name -ceq $assetName } | Select-Object -First 1
if ($null -eq $asset) {
    throw "asset '$assetName' not found in release '$($selectedParts.Normalized)' of $Repository"
}

$assetSha256 = $null
$digestProperty = $asset.PSObject.Properties['digest']
if ($null -ne $digestProperty -and $null -ne $digestProperty.Value) {
    $digest = [string]$digestProperty.Value
    $digestMatch = [regex]::Match(
        $digest,
        '^sha256:([0-9A-Fa-f]{64})$',
        [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if ($digestMatch.Success) {
        $assetSha256 = $digestMatch.Groups[1].Value.ToLowerInvariant()
    } elseif ($digest -match '(?i)^sha256:') {
        throw "malformed sha256 digest on asset '$assetName': '$digest'"
    }
}

$releaseUrl = [string]$selected.html_url
if ([string]::IsNullOrWhiteSpace($releaseUrl)) {
    $releaseUrl = "https://github.com/$Repository/releases/tag/$($selected.tag_name)"
}
$assetUrl = [string]$asset.browser_download_url
if ([string]::IsNullOrWhiteSpace($assetUrl)) {
    throw "asset '$assetName' has no browser_download_url"
}

$result = [ordered]@{
    pinned          = $CurrentVersion
    latest          = $selectedParts.Normalized
    updateAvailable = (Compare-VersionParts -Left $selectedParts -Right $currentParts) -gt 0
    releaseUrl      = $releaseUrl
    assetName       = $assetName
    assetUrl        = $assetUrl
    assetSha256     = $assetSha256
}
Write-Output ($result | ConvertTo-Json -Compress -Depth 4)
