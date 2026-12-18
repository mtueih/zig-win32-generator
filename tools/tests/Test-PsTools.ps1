# SPDX-License-Identifier: ISC
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$toolsDir = Join-Path $repoRoot 'tools'
$versions = Get-Content -LiteralPath (Join-Path $repoRoot 'versions.json') -Raw | ConvertFrom-Json
$pinnedVersion = [string]$versions.win32metadata.version
$pinnedHash = ([string]$versions.win32metadata.nupkgSha256).ToLowerInvariant()
$minZig = [string]$versions.zig

$script:TempRoots = [System.Collections.Generic.List[string]]::new()
$script:Passed = 0
$script:Failed = 0
$script:Skipped = 0
$script:DownloadedNupkg = $null

function New-TempRoot {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ('ps-tools-test-' + [guid]::NewGuid().ToString('N'))
    [void][System.IO.Directory]::CreateDirectory($path)
    [void]$script:TempRoots.Add($path)
    return $path
}

function Remove-TempRoot {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ([System.IO.Directory]::Exists($Path)) {
        [System.IO.Directory]::Delete($Path, $true)
    }
    [void]$script:TempRoots.Remove($Path)
}

function Assert-True {
    param([bool]$Condition, [Parameter(Mandatory = $true)][string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Equal {
    param($Actual, $Expected, [Parameter(Mandatory = $true)][string]$Message)
    if ($Actual -ne $Expected) {
        throw "$Message (expected '$Expected', got '$Actual')"
    }
}

function Invoke-Tool {
    param(
        [Parameter(Mandatory = $true)][string]$Script,
        [string[]]$Arguments = @()
    )

    $stderrPath = Join-Path $script:SharedRoot ('stderr-' + [guid]::NewGuid().ToString('N') + '.txt')
    $scriptName = if ($Script.EndsWith('.ps1')) { $Script } else { "$Script.ps1" }
    $invokeArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $toolsDir $scriptName)) + $Arguments
    $lines = @(& pwsh @invokeArgs 2> $stderrPath)
    $exitCode = $LASTEXITCODE
    $stderrText = if ([System.IO.File]::Exists($stderrPath)) { Get-Content -LiteralPath $stderrPath -Raw } else { '' }
    if ([System.IO.File]::Exists($stderrPath)) { [System.IO.File]::Delete($stderrPath) }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Lines    = $lines
        Output   = ($lines -join "`n")
        Stderr   = $stderrText
    }
}

function Get-Sha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-NumericVersionCore {
    param([Parameter(Mandatory = $true)][string]$Value)
    $withoutV = $Value -replace '^v', ''
    return [version](($withoutV -split '-')[0])
}

function New-ZipWithEntries {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][object[]]$Entries
    )

    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Create)
    try {
        $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            foreach ($entrySpec in $Entries) {
                $entry = $archive.CreateEntry([string]$entrySpec.Name, [System.IO.Compression.CompressionLevel]::Optimal)
                $bytesProperty = $entrySpec.PSObject.Properties['Bytes']
                $bytes = if ($null -ne $bytesProperty -and $null -ne $bytesProperty.Value) { [byte[]]$bytesProperty.Value } else { [System.Text.Encoding]::UTF8.GetBytes('payload') }
                $entryStream = $entry.Open()
                try { $entryStream.Write($bytes, 0, $bytes.Length) } finally { $entryStream.Dispose() }
            }
        } finally { $archive.Dispose() }
    } finally { $stream.Dispose() }
}

function Invoke-Zig {
    param(
        [Parameter(Mandatory = $true)][string]$WorkingDirectory,
        [string[]]$Arguments = @()
    )

    Push-Location $WorkingDirectory
    try {
        $lines = @(& zig @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
        return [pscustomobject]@{ ExitCode = $exitCode; Text = ($lines -join "`n") }
    } finally { Pop-Location }
}

function Pass-Test {
    param([Parameter(Mandatory = $true)][string]$Name)
    $script:Passed++
    Write-Host "PASS $Name"
}

function Fail-Test {
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][string]$Message)
    $script:Failed++
    Write-Host "FAIL $Name`: $Message"
}

$script:SharedRoot = New-TempRoot

try {
    # 1. Downloader: fresh verified download, reuse, and mismatch preservation.
    $name = 'Get-Win32MetadataPackage'
    try {
        $cache = Join-Path $script:SharedRoot 'download-cache'
        $nupkgName = "Microsoft.Windows.SDK.Win32Metadata.$pinnedVersion.nupkg"

        $first = Invoke-Tool $name -Arguments @('-Version', $pinnedVersion, '-NupkgSha256', $pinnedHash, '-CacheDir', $cache)
        Assert-True ($first.ExitCode -eq 0) "fresh download failed: $($first.Stderr)"
        Assert-True ($first.Lines.Count -eq 1) "fresh download must print only the path, got: $($first.Output)"
        $downloaded = [string]$first.Lines[0]
        Assert-Equal ([System.IO.Path]::GetFileName($downloaded)) $nupkgName 'unexpected nupkg file name'
        Assert-True ([System.IO.File]::Exists($downloaded)) 'downloaded nupkg is missing'
        Assert-Equal (Get-Sha256 -Path $downloaded) $pinnedHash 'downloaded nupkg hash mismatch'
        $script:DownloadedNupkg = $downloaded

        $written = [System.IO.File]::GetLastWriteTimeUtc($downloaded)
        $second = Invoke-Tool $name -Arguments @('-Version', $pinnedVersion, '-NupkgSha256', $pinnedHash, '-CacheDir', $cache)
        Assert-True ($second.ExitCode -eq 0) "reuse failed: $($second.Stderr)"
        Assert-Equal ([string]$second.Lines[0]) $downloaded 'reuse returned a different path'
        Assert-Equal ([System.IO.File]::GetLastWriteTimeUtc($downloaded)) $written 'reuse rewrote the cached nupkg'
        Assert-Equal (@(Get-ChildItem -LiteralPath $cache -File).Count) 1 'cache should hold exactly the nupkg'

        $badCache = Join-Path $script:SharedRoot 'bad-cache'
        [void][System.IO.Directory]::CreateDirectory($badCache)
        $badPath = Join-Path $badCache $nupkgName
        $garbage = [System.Text.Encoding]::ASCII.GetBytes('this is not the expected nupkg')
        [System.IO.File]::WriteAllBytes($badPath, $garbage)
        $badBefore = [Convert]::ToBase64String($garbage)
        $bad = Invoke-Tool $name -Arguments @('-Version', $pinnedVersion, '-NupkgSha256', $pinnedHash, '-CacheDir', $badCache)
        Assert-True ($bad.ExitCode -ne 0) 'mismatched cached file must fail'
        Assert-True ($bad.Stderr -match 'sha256 mismatch') "expected mismatch diagnostic, got: $($bad.Stderr)"
        Assert-Equal ([Convert]::ToBase64String([System.IO.File]::ReadAllBytes($badPath))) $badBefore 'mismatched cached file was modified'
        Assert-Equal (@(Get-ChildItem -LiteralPath $badCache -File).Count) 1 'failed download left extra files'

        $badHash = Invoke-Tool $name -Arguments @('-Version', $pinnedVersion, '-NupkgSha256', 'deadbeef', '-CacheDir', $cache)
        Assert-True ($badHash.ExitCode -ne 0) 'invalid sha256 argument must fail'
        Pass-Test "$name (download, reuse, mismatch)"
    } catch { Fail-Test $name ("line {0}: {1}" -f $_.InvocationInfo.ScriptLineNumber, $_.Exception.Message) }

    # 2. Expander: real package layout, manifest schema, and replacement.
    $name = 'Expand-Win32MetadataPackage (real package)'
    try {
        Assert-True ($null -ne $script:DownloadedNupkg) 'no downloaded nupkg available from downloader test'
        $out = Join-Path $script:SharedRoot 'extracted'
        [void][System.IO.Directory]::CreateDirectory($out)
        [System.IO.File]::WriteAllText((Join-Path $out 'stale.txt'), 'old output')
        $result = Invoke-Tool 'Expand-Win32MetadataPackage.ps1' -Arguments @('-NupkgPath', $script:DownloadedNupkg, '-OutputDir', $out)
        Assert-True ($result.ExitCode -eq 0) "extraction failed: $($result.Stderr)"
        Assert-True ($result.Lines.Count -eq 1) "expander must print only the manifest path, got: $($result.Output)"

        $manifestPath = [string]$result.Lines[0]
        Assert-Equal $manifestPath (Join-Path $out 'assemblies.json') 'unexpected manifest path'
        $bytes = [System.IO.File]::ReadAllBytes($manifestPath)
        Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'manifest has a UTF-8 BOM'
        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        Assert-True ($null -ne $manifest.assemblies) "manifest must have an assemblies property: $(Get-Content -LiteralPath $manifestPath -Raw)"
        $entries = @($manifest.assemblies)
        Assert-Equal $entries.Count 2 'expected two winmd assemblies'
        $paths = @($entries | ForEach-Object { [string]$_.path })
        Assert-Equal ($paths -join '|') (@($paths | Sort-Object -CaseSensitive) -join '|') 'manifest entries must be sorted'
        Assert-True ($paths -contains 'Windows.Win32.winmd') 'Windows.Win32.winmd missing'
        Assert-True ($paths -contains 'Microsoft.Direct3D.D3D12.winmd') 'Microsoft.Direct3D.D3D12.winmd missing'
        foreach ($entry in $entries) {
            $extracted = Join-Path $out ([string]$entry.path)
            Assert-True ([System.IO.File]::Exists($extracted)) "extracted file missing: $($entry.path)"
            Assert-Equal ([long]$entry.size) ([long][System.IO.FileInfo]::new($extracted).Length) "size mismatch: $($entry.path)"
            Assert-Equal ([string]$entry.sha256) (Get-Sha256 -Path $extracted) "hash mismatch: $($entry.path)"
        }
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $out 'stale.txt'))) 'stale output file survived replacement'
        $names = @(Get-ChildItem -LiteralPath $out -File | ForEach-Object Name | Sort-Object) -join '|'
        Assert-Equal $names 'assemblies.json|Microsoft.Direct3D.D3D12.winmd|Windows.Win32.winmd' 'unexpected extracted file set'
        Pass-Test "$name (manifest, hashes, replacement)"
    } catch { Fail-Test $name ("line {0}: {1}" -f $_.InvocationInfo.ScriptLineNumber, $_.Exception.Message) }

    # 3. Expander: synthetic unsafe, duplicate, and empty archives.
    $name = 'Expand-Win32MetadataPackage (synthetic archives)'
    try {
        $root = New-TempRoot
        try {
            $cases = @(
                [pscustomobject]@{ Label = 'traversal'; Names = @('../escape.winmd', 'safe.winmd'); Expect = 'unsafe traversal' }
                [pscustomobject]@{ Label = 'backslash traversal'; Names = @('nested\..\evil.winmd', 'safe.winmd'); Expect = 'unsafe traversal' }
                [pscustomobject]@{ Label = 'rooted'; Names = @('/abs.winmd', 'safe.winmd'); Expect = 'unsafe rooted' }
                [pscustomobject]@{ Label = 'duplicate'; Names = @('a/foo.winmd', 'a\foo.winmd'); Expect = 'duplicate' }
                [pscustomobject]@{ Label = 'empty'; Names = @('notes.txt'); Expect = 'no .winmd' }
            )
            foreach ($case in $cases) {
                $caseDir = Join-Path $root $case.Label
                [void][System.IO.Directory]::CreateDirectory($caseDir)
                $zipPath = Join-Path $caseDir 'fake.nupkg'
                $zipEntries = @($case.Names | ForEach-Object { [pscustomobject]@{ Name = $_ } })
                New-ZipWithEntries -Path $zipPath -Entries $zipEntries
                $out = Join-Path $caseDir 'out'
                [void][System.IO.Directory]::CreateDirectory($out)
                [System.IO.File]::WriteAllText((Join-Path $out 'keep.txt'), 'keep me')

                $result = Invoke-Tool 'Expand-Win32MetadataPackage.ps1' -Arguments @('-NupkgPath', $zipPath, '-OutputDir', $out)
                Assert-True ($result.ExitCode -ne 0) "$($case.Label): expected failure"
                Assert-True ($result.Stderr -match [regex]::Escape($case.Expect)) "$($case.Label): expected '$($case.Expect)', got: $($result.Stderr)"
                Assert-True (Test-Path -LiteralPath (Join-Path $out 'keep.txt')) "$($case.Label): existing output was altered"
                Assert-Equal (@(Get-ChildItem -LiteralPath $out -File).Count) 1 "$($case.Label): partial output was written"
                Assert-True (-not (Test-Path -LiteralPath (Join-Path $caseDir 'escape.winmd'))) "$($case.Label): zip entry escaped staging"
                Assert-Equal (@(Get-ChildItem -LiteralPath $caseDir -Directory | Where-Object Name -match '\.(staging|backup)-').Count) 0 "$($case.Label): staging/backup directory leaked"
            }

            $safeDir = Join-Path $root 'safe'
            [void][System.IO.Directory]::CreateDirectory($safeDir)
            $safeZip = Join-Path $safeDir 'safe.nupkg'
            New-ZipWithEntries -Path $safeZip -Entries @(
                [pscustomobject]@{ Name = 'lib/Nested.WINMD' }
                [pscustomobject]@{ Name = 'root.winmd' }
                [pscustomobject]@{ Name = 'notes.txt' }
            )
            $safeOut = Join-Path $safeDir 'out'
            $safeResult = Invoke-Tool 'Expand-Win32MetadataPackage.ps1' -Arguments @('-NupkgPath', $safeZip, '-OutputDir', $safeOut)
            Assert-True ($safeResult.ExitCode -eq 0) "safe extraction failed: $($safeResult.Stderr)"
            $safeManifest = Get-Content -LiteralPath (Join-Path $safeOut 'assemblies.json') -Raw | ConvertFrom-Json
            $safePaths = @($safeManifest.assemblies | ForEach-Object { [string]$_.path })
            Assert-Equal ($safePaths -join '|') 'lib/Nested.WINMD|root.winmd' 'safe paths were not normalized and sorted'
            Assert-True (Test-Path -LiteralPath (Join-Path $safeOut 'lib\Nested.WINMD')) 'nested winmd not extracted'
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $safeOut 'notes.txt'))) 'non-winmd entry was extracted'
            Pass-Test "$name (zip-slip, duplicates, empty, safe paths)"
        } finally { Remove-TempRoot $root }
    } catch { Fail-Test $name ("line {0}: {1}" -f $_.InvocationInfo.ScriptLineNumber, $_.Exception.Message) }

    # 4. Package assembler: exact files, determinism, Zig build, and consumer import.
    $name = 'New-ZigPackage'
    try {
        $root = New-TempRoot
        try {
            $lib = Join-Path $root 'lib'
            [void][System.IO.Directory]::CreateDirectory((Join-Path $lib 'src\sub'))
            [System.IO.File]::WriteAllText((Join-Path $lib 'src\root.zig'), "pub fn answer() u32 { return 42; }`n")
            [System.IO.File]::WriteAllText((Join-Path $lib 'src\sub\helper.zig'), "pub const value: u32 = 7;`n")
            foreach ($decoy in @('README.md', 'LICENSE', 'GENERATION_REPORT.txt', 'extra.txt')) {
                [System.IO.File]::WriteAllText((Join-Path $lib $decoy), 'must not be copied')
            }

            $pkgArgs = @('-LibraryDir', $lib, '-Name', 'toy', '-Version', '0.1.0', '-Fingerprint', '0x6705a76e0de2c94e', '-MinimumZigVersion', $minZig)
            $out1 = Join-Path $root 'toy1'
            $out2 = Join-Path $root 'toy2'
            $first = Invoke-Tool 'New-ZigPackage.ps1' -Arguments ($pkgArgs + @('-OutputDir', $out1))
            Assert-True ($first.ExitCode -eq 0) "package generation failed: $($first.Stderr)"
            $second = Invoke-Tool 'New-ZigPackage.ps1' -Arguments ($pkgArgs + @('-OutputDir', $out2))
            Assert-True ($second.ExitCode -eq 0) "second package generation failed: $($second.Stderr)"

            $expectedFiles = @('build.zig', 'build.zig.zon', 'src/root.zig', 'src/sub/helper.zig')
            foreach ($out in @($out1, $out2)) {
                $actualFiles = @(Get-ChildItem -LiteralPath $out -Recurse -File | ForEach-Object {
                    $_.FullName.Substring($out.Length + 1).Replace('\', '/')
                } | Sort-Object)
                Assert-Equal ($actualFiles -join '|') ($expectedFiles -join '|') "unexpected file set in $out"
                foreach ($relative in $expectedFiles) {
                    Assert-Equal (Get-Sha256 -Path (Join-Path $out $relative)) (Get-Sha256 -Path (Join-Path $out2 $relative)) "non-deterministic file: $relative"
                }
            }
            $buildZig = Get-Content -LiteralPath (Join-Path $out1 'build.zig') -Raw
            Assert-True ($buildZig -match 'b\.addModule\("toy",') 'build.zig does not expose the module'
            Assert-True ($buildZig -match 'b\.path\("src/root\.zig"\)') 'build.zig does not point at src/root.zig'
            $zon = Get-Content -LiteralPath (Join-Path $out1 'build.zig.zon') -Raw
            foreach ($fragment in @('.name = .toy', '.version = "0.1.0"', '.fingerprint = 0x6705a76e0de2c94e', ('.minimum_zig_version = "' + $minZig + '"'), '.dependencies = .{}', '"src"')) {
                Assert-True ($zon.Contains($fragment)) "build.zig.zon missing '$fragment'"
            }
            Assert-True ($zon -notmatch '\{\{') 'unresolved placeholder in build.zig.zon'
            Assert-True ($zon -notmatch '"(README|LICENSE|GENERATION_REPORT)') 'build.zig.zon includes forbidden paths'

            # Replacing an existing output must be atomic and leave no stale files.
            [System.IO.File]::WriteAllText((Join-Path $out1 'stale.txt'), 'old output')
            $replaced = Invoke-Tool 'New-ZigPackage.ps1' -Arguments ($pkgArgs + @('-OutputDir', $out1))
            Assert-True ($replaced.ExitCode -eq 0) "output replacement failed: $($replaced.Stderr)"
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $out1 'stale.txt'))) 'stale output survived replacement'

            $fingerprint = '0x6705a76e0de2c94e'
            $zigBuild = Invoke-Zig -WorkingDirectory $out1 -Arguments @('build')
            if ($zigBuild.ExitCode -ne 0) {
                $suggestion = [regex]::Match($zigBuild.Text, 'use this value: (0x[0-9a-fA-F]+)')
                Assert-True ($suggestion.Success) "zig build failed: $($zigBuild.Text)"
                $fingerprint = $suggestion.Groups[1].Value
                $regenerated = Invoke-Tool 'New-ZigPackage.ps1' -Arguments @('-LibraryDir', $lib, '-OutputDir', $out1, '-Name', 'toy', '-Version', '0.1.0', '-Fingerprint', $fingerprint, '-MinimumZigVersion', $minZig)
                Assert-True ($regenerated.ExitCode -eq 0) "regeneration failed: $($regenerated.Stderr)"
                $zigBuild = Invoke-Zig -WorkingDirectory $out1 -Arguments @('build')
                Assert-True ($zigBuild.ExitCode -eq 0) "zig build still failed: $($zigBuild.Text)"
            }

            $noRoot = Join-Path $root 'no-root'
            [void][System.IO.Directory]::CreateDirectory((Join-Path $noRoot 'src'))
            $invalidLib = Invoke-Tool 'New-ZigPackage.ps1' -Arguments @('-LibraryDir', $noRoot, '-OutputDir', (Join-Path $root 'invalid-out'), '-Name', 'toy', '-Version', '0.1.0', '-Fingerprint', $fingerprint, '-MinimumZigVersion', $minZig)
            Assert-True ($invalidLib.ExitCode -ne 0) 'missing src/root.zig must fail'

            $consumer = Join-Path $root 'consumer'
            [void][System.IO.Directory]::CreateDirectory((Join-Path $consumer 'src'))
            $consumerZon = @'
.{
    .name = .smoke,
    .version = "0.0.0",
    .fingerprint = 0x4946e97af35e9b14,
    .minimum_zig_version = "0.17.1",
    .dependencies = .{ .toy = .{ .path = "../toy1" } },
    .paths = .{ "build.zig", "build.zig.zon", "src" },
}
'@
            $consumerBuild = @'
const std = @import("std");
pub fn build(b: *std.Build) void {
    const dep = b.dependency("toy", .{});
    const toy_mod = dep.module("toy");
    const exe = b.addExecutable(.{
        .name = "smoke",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = b.standardTargetOptions(.{}),
            .optimize = b.standardOptimizeOption(.{}),
            .imports = &.{.{ .name = "toy", .module = toy_mod }},
        }),
    });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    const run_step = b.step("run", "run smoke");
    run_step.dependOn(&run.step);
}
'@
            $consumerMain = @'
const std = @import("std");
const toy = @import("toy");
pub fn main() void {
    std.debug.print("answer={d}", .{toy.answer()});
}
'@
            [System.IO.File]::WriteAllText((Join-Path $consumer 'build.zig.zon'), $consumerZon)
            [System.IO.File]::WriteAllText((Join-Path $consumer 'build.zig'), $consumerBuild)
            [System.IO.File]::WriteAllText((Join-Path $consumer 'src\main.zig'), $consumerMain)
            $consumerRun = Invoke-Zig -WorkingDirectory $consumer -Arguments @('build', 'run')
            if ($consumerRun.ExitCode -ne 0 -and $consumerRun.Text -match 'use this value: (0x[0-9a-fA-F]+)') {
                $consumerZon = $consumerZon -replace '0x[0-9a-fA-F]{16}', $Matches[1]
                [System.IO.File]::WriteAllText((Join-Path $consumer 'build.zig.zon'), $consumerZon)
                $consumerRun = Invoke-Zig -WorkingDirectory $consumer -Arguments @('build', 'run')
            }
            Assert-True ($consumerRun.ExitCode -eq 0) "consumer build failed: $($consumerRun.Text)"
            Assert-True ($consumerRun.Text -match 'answer=42') "consumer did not import the package: $($consumerRun.Text)"
            Pass-Test "$name (exact files, determinism, zig build, consumer import)"
        } finally { Remove-TempRoot $root }
    } catch { Fail-Test $name ("line {0}: {1}" -f $_.InvocationInfo.ScriptLineNumber, $_.Exception.Message) }

    # 5. Update checker: live GitHub query and JSON contract.
    $name = 'Test-Win32MetadataUpdate'
    try {
        $result = Invoke-Tool 'Test-Win32MetadataUpdate.ps1' -Arguments @('-CurrentVersion', $pinnedVersion)
        Assert-True ($result.ExitCode -eq 0) "live query failed: $($result.Stderr)"
        Assert-True ($result.Lines.Count -eq 1) "update tool must print one JSON object, got: $($result.Output)"
        $json = $result.Output | ConvertFrom-Json
        $expectedKeys = @('assetName', 'assetSha256', 'assetUrl', 'latest', 'pinned', 'releaseUrl', 'updateAvailable')
        $actualKeys = @($json.PSObject.Properties.Name | Sort-Object)
        Assert-Equal ($actualKeys -join '|') ($expectedKeys -join '|') 'unexpected JSON keys'
        Assert-Equal ([string]$json.pinned) $pinnedVersion 'pinned value mismatch'
        Assert-True (([string]$json.latest) -match '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$') "invalid latest version: $($json.latest)"
        Assert-True ($json.updateAvailable -is [bool]) 'updateAvailable must be a JSON boolean'
        Assert-True (([string]$json.releaseUrl) -match '^https://github\.com/microsoft/win32metadata/releases/') 'invalid releaseUrl'
        Assert-Equal ([string]$json.assetName) "Microsoft.Windows.SDK.Win32Metadata.$($json.latest).nupkg" 'unexpected assetName'
        Assert-True (([string]$json.assetName) -notmatch 'WinmdGenerator') 'selected the generator asset instead of the metadata nupkg'
        Assert-True ($json.assetUrl.Contains([string]$json.assetName)) 'assetUrl does not name the selected asset'
        if ($null -ne $json.assetSha256) {
            Assert-True (([string]$json.assetSha256) -match '^[0-9a-f]{64}$') "invalid assetSha256: $($json.assetSha256)"
        }

        $expectedUpdate = (Get-NumericVersionCore -Value ([string]$json.latest)) -gt (Get-NumericVersionCore -Value $pinnedVersion)
        Assert-True ($json.updateAvailable -eq $expectedUpdate) 'updateAvailable does not match numeric comparison'

        # Extra live comparisons consume API quota; run them only when authenticated.
        if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_TOKEN)) {
            $newer = Invoke-Tool 'Test-Win32MetadataUpdate.ps1' -Arguments @('-CurrentVersion', '0.0.0')
            Assert-True ($newer.ExitCode -eq 0) "newer-version query failed: $($newer.Stderr)"
            Assert-True (($newer.Output | ConvertFrom-Json).updateAvailable -eq $true) '0.0.0 should report an update'
            $older = Invoke-Tool 'Test-Win32MetadataUpdate.ps1' -Arguments @('-CurrentVersion', '999.999.999')
            Assert-True ($older.ExitCode -eq 0) "older-version query failed: $($older.Stderr)"
            Assert-True (($older.Output | ConvertFrom-Json).updateAvailable -eq $false) '999.999.999 should not report an update'
        }
        $invalid = Invoke-Tool 'Test-Win32MetadataUpdate.ps1' -Arguments @('-CurrentVersion', 'not-a-version')
        Assert-True ($invalid.ExitCode -ne 0) 'invalid CurrentVersion must fail'
        Pass-Test "$name (live JSON contract and numeric comparison)"
    } catch {
        if ($_.Exception.Message -match 'rate limit') {
            $script:Skipped++
            Write-Host "SKIP $name (GitHub API rate limit; set GITHUB_TOKEN to run the live check)"
        } else {
            Fail-Test $name ("line {0}: {1}" -f $_.InvocationInfo.ScriptLineNumber, $_.Exception.Message)
        }
    }
} finally {
    foreach ($root in @($script:TempRoots)) {
        if ([System.IO.Directory]::Exists($root)) {
            [System.IO.Directory]::Delete($root, $true)
        }
    }
}

Write-Host "Passed: $script:Passed; Failed: $script:Failed; Skipped: $script:Skipped"
if ($script:Failed -gt 0) { exit 1 }
exit 0
