#!/usr/bin/env pwsh
# SPDX-License-Identifier: ISC
[CmdletBinding()]
param(
    # Skips the online resolution of the pinned action SHAs. Used by the
    # offline tool tests, where the network is not available.
    [switch]$SkipPinResolution
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$workflowDir = Join-Path $repoRoot '.github/workflows'
$failures = [System.Collections.Generic.List[string]]::new()

function Assert-Condition {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { [void]$failures.Add($Message) }
}

function Assert-SelfTestAfterPipeline {
    param([string]$Text, [string]$Name)
    $pipeline = 'tools/Invoke-Tests.ps1 -Determinism'
    $selfTest = 'dotnet run --project exporter/WinmdExporter -c Release -- --self-test'
    $explicitManifest = '--self-test-real-manifest zig-out/winmd/assemblies.json'
    $pipelineMatches = [regex]::Matches($Text, [regex]::Escape($pipeline))
    $selfTestMatches = [regex]::Matches($Text, [regex]::Escape($selfTest))
    Assert-Condition ($pipelineMatches.Count -eq 1) "$Name must run the full pipeline exactly once"
    Assert-Condition ($selfTestMatches.Count -eq 1) "$Name must run exporter self-tests exactly once"
    # The self-test must name the manifest explicitly. Without it the tool
    # reports the real-metadata determinism check as not run, and the job
    # passes without ever having exercised the real input.
    Assert-Condition ($Text.Contains($explicitManifest)) "$Name must pass the real WinMD manifest to the exporter self-test explicitly"
    if ($pipelineMatches.Count -eq 1 -and $selfTestMatches.Count -eq 1) {
        Assert-Condition ($selfTestMatches[0].Index -gt $pipelineMatches[0].Index) "$Name must run exporter self-tests after the full pipeline generates the real WinMD manifest"
    }
}

$expectedPins = @{
    'actions/checkout' = '3d3c42e5aac5ba805825da76410c181273ba90b1'
    'actions/setup-dotnet' = '0f4a354dd5547a28c70b7853dbd95d5b67886e73'
    'mlugg/setup-zig' = 'd1434d08867e3ee9daa34448df10607b98908d29'
    'actions/cache' = '55cc8345863c7cc4c66a329aec7e433d2d1c52a9'
    'actions/upload-artifact' = 'cf430e030ddbb5b0abf93d22962f4752f3646cd9'
    'actions/setup-python' = '6d4fd22b20465ccc0f7354476588e8df7c9ca0e0'
}

foreach ($file in Get-ChildItem -LiteralPath $workflowDir -Filter '*.yml' -File) {
    $text = Get-Content -LiteralPath $file.FullName -Raw
    Assert-Condition ($text -match '(?m)^permissions:\s*\r?\n\s+contents: read\s*\r?\n') "$($file.Name): workflow default must be contents: read"
    Assert-Condition ($text -notmatch 'continue-on-error:\s*true') "$($file.Name): failures must not be hidden"
    Assert-Condition ($text -notmatch 'gh pr merge|gh pr ready|--auto') "$($file.Name): update automation must not merge"
    Assert-Condition ($text -notmatch 'pull_request_target') "$($file.Name): privileged fork-code trigger is forbidden"
    foreach ($match in [regex]::Matches($text, '(?m)^\s*-?\s*uses:\s*([^\s#]+)(?:\s*#\s*(v[^\s]+))?')) {
        $reference = $match.Groups[1].Value
        if ($reference.StartsWith('./')) { continue }
        $parts = $reference -split '@'
        Assert-Condition ($parts.Count -eq 2 -and $expectedPins.ContainsKey($parts[0])) "$($file.Name): unexpected external action $reference"
        if ($parts.Count -eq 2 -and $expectedPins.ContainsKey($parts[0])) {
            Assert-Condition ($parts[1] -ceq $expectedPins[$parts[0]]) "$($file.Name): wrong or non-SHA pin for $($parts[0])"
            Assert-Condition ($match.Groups[2].Success) "$($file.Name): missing release-version comment for $($parts[0])"
        }
    }
}

$verify = Get-Content -LiteralPath (Join-Path $workflowDir 'verify.yml') -Raw
Assert-Condition ($verify -match '(?s)\blint:\s*\r?\n\s+name: lint\b.*?zig fmt --check src/emit.zig test/runtime_test.zig.*?dotnet format exporter/WinmdExporter --verify-no-changes') 'verify workflow must include Zig checks for changed binding-emitter/runtime sources and the exporter C# format check'
Assert-Condition ($verify -match '(?m)^\s+verify:\s*\r?\n\s+name: verify\s*\r?\n') 'independent required check must have stable job name verify'
Assert-SelfTestAfterPipeline -Text $verify -Name 'verify'
Assert-Condition ($verify.Contains('tools/tests/Test-PsTools.ps1') -and $verify.Contains('tools/tests/Invoke-VerifyToolTests.ps1')) 'verify must run both PowerShell test suites'
Assert-Condition ($verify.Contains('tools/tests/Test-ZigPinUpdate.ps1')) 'verify must test Zig pin dry-run and rollback behavior'
Assert-Condition ($verify.Contains('tools/tests/Test-PackedFlags.ps1')) 'verify must test the packed Flags helper contract'
Assert-Condition ($verify.Contains('tools/Invoke-Tests.ps1 -Determinism')) 'verify must run full pipeline/determinism/ABI/runtime suite'
Assert-Condition ($verify -match "cancel-in-progress:\s*\$\{\{ github.event_name == 'pull_request' \}\}") 'required main checks must not be cancelled by a later push'
Assert-Condition ($verify.Contains('tools/tests/Test-IrSchema.ps1')) 'verify must run the IR v2 schema test so the schema contract cannot silently rot'
Assert-Condition ($verify.Contains('WIN32ZIG_PYTHON') -and $verify.Contains('actions/setup-python@' + $expectedPins['actions/setup-python'])) 'verify must pin the Python interpreter used by the IR schema test and expose it as WIN32ZIG_PYTHON'
Assert-Condition ($verify.Contains('dotnet-version: ${{ steps.lock.outputs.dotnet_sdk_version }}') -and -not ($verify -match "dotnet-version:\s*'10\.0\.x'")) 'verify must use the locked .NET SDK version, not a floating 10.0.x'
Assert-Condition ($verify.Contains('tools/tests/Test-PackageZigPin.ps1')) 'verify must assert the generated package pins the exact locked Zig version'

foreach ($name in $expectedPins.Keys) {
    $sha = $expectedPins[$name]
    Assert-Condition ($sha -match '^[0-9a-f]{40}$') "pinned SHA for $name is not a full 40-character commit SHA: '$sha'"
}

if (-not $SkipPinResolution) {
    # A SHA that does not exist breaks the workflow before it runs a single
    # step, so the failure looks like a setup error rather than a policy
    # violation. The pins are therefore resolved against GitHub when the
    # network allows it.
    foreach ($name in $expectedPins.Keys) {
        $sha = $expectedPins[$name]
        $url = "https://api.github.com/repos/$name/commits/$sha"
        try {
            $response = Invoke-RestMethod -Uri $url -Headers @{ 'User-Agent' = 'zig-win32-generator-ci-governance' } -TimeoutSec 30 -ErrorAction Stop
            Assert-Condition ($response.sha -ceq $sha) "pinned SHA for $name does not resolve to itself on GitHub"
        } catch {
            $status = $null
            if ($_.Exception.PSObject.Properties['Response'] -and $null -ne $_.Exception.Response) {
                $status = [int]$_.Exception.Response.StatusCode
            }
            if ($status -eq 404 -or $status -eq 422) {
                # The commit does not exist. GitHub answers 422 for an
                # unparsable object id and 404 for an unknown repository or
                # commit; both mean the pin cannot be resolved. GitHub cannot
                # resolve the action at run time either, and the workflow
                # fails in its setup step, which looks like an infrastructure
                # error rather than a policy violation. This has to fail here
                # instead.
                [void]$failures.Add("pinned SHA for $name does not exist on GitHub: $sha")
            } else {
                # A network failure must not fail the policy check: the
                # workflow cannot run without the network either, and the CI
                # job that would use the pin is what reports a bad one.
                Write-Host "note: could not resolve the pin for $name online ($($_.Exception.Message))"
            }
        }
    }
}

foreach ($name in @('win32metadata-update.yml', 'zig-update.yml')) {
    $text = Get-Content -LiteralPath (Join-Path $workflowDir $name) -Raw
    Assert-Condition ($text -match '(?s)permissions:\s*\r?\n\s+contents: write\s*\r?\n\s+issues: write\s*\r?\n\s+pull-requests: write') "${name}: candidate job needs only scoped write permissions"
    Assert-Condition ($text.Contains('persist-credentials: false')) "${name}: checkout must not persist write credentials"
    Assert-Condition ($text.Contains('git rev-parse HEAD') -and $text.Contains('candidateSha')) "${name}: candidate commit SHA must be recorded"
    Assert-Condition ($text.Contains('--force-with-lease=refs/heads/') -and $text.Contains('git ls-remote')) "${name}: remote update must use an explicit observed lease"
    Assert-Condition ($text.Contains('CANDIDATE_SHA`:refs/heads/')) "${name}: push must bind the recorded candidate SHA"
    Assert-Condition ($text.Contains('independent verify check') -and $text.Contains('human')) "${name}: PR must require independent verification and human review"
    Assert-Condition ($text.Contains('tools/Invoke-Tests.ps1 -Determinism')) "${name}: local candidate verification must remain complete"
    Assert-SelfTestAfterPipeline -Text $text -Name $name
    Assert-Condition ($text.Contains('dotnet-version: ${{ steps.lock.outputs.dotnet_sdk_version }}') -and -not ($text -match "dotnet-version:\s*'10\.0\.x'")) "${name}: must use the locked .NET SDK version, not a floating 10.0.x"
}

$dependabot = Get-Content -LiteralPath (Join-Path $repoRoot '.github/dependabot.yml') -Raw
Assert-Condition ($dependabot.Contains('package-ecosystem: github-actions') -and $dependabot.Contains('interval: weekly')) 'Dependabot must propose weekly action updates'
$zigUpdate = Get-Content -LiteralPath (Join-Path $workflowDir 'zig-update.yml') -Raw
Assert-Condition ($zigUpdate.Contains('$LASTEXITCODE -notin @(0, 2)')) 'directory differences must remain reviewable instead of aborting the candidate PR'
$governance = Get-Content -LiteralPath (Join-Path $repoRoot '.github/CI-GOVERNANCE.md') -Raw
Assert-Condition ($governance.Contains('repository administrator') -and $governance.Contains('`verify`') -and $governance.Contains('No protected') ) 'governance must document administrator-owned protection without claiming it exists'
$releasePath = Join-Path $repoRoot '.github/RELEASE.md'
Assert-Condition (Test-Path -LiteralPath $releasePath -PathType Leaf) 'RELEASE.md runbook must exist so the release process is concrete and checkable'
$release = Get-Content -LiteralPath $releasePath -Raw
Assert-Condition ($release.Contains('binding_version') -and $release.Contains('signed') -and $release.Contains('SHA-256') -and $release.Contains('No tag and no GitHub release exist') ) 'RELEASE.md must tie the release to lock.json binding_version and state plainly that no tag or release exists yet'

if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Host "FAIL $_" }
    exit 1
}
Write-Host 'PASS CI governance static policy'
exit 0
