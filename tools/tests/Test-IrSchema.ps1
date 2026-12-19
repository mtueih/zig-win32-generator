[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$schemaPath = Join-Path $repoRoot 'schema/ir-v2.schema.json'
$fixtureDir = Join-Path $repoRoot 'test/ir-fixtures'
$manifestPath = Join-Path $fixtureDir 'manifest.json'
$recordsPath = Join-Path $fixtureDir 'records.jsonl'
$validatorPath = Join-Path $fixtureDir 'validate_ir_schema.py'

try {
    $null = Get-Content -LiteralPath $schemaPath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
} catch {
    [Console]::Error.WriteLine("Invalid JSON schema at '$schemaPath': $($_.Exception.Message)")
    exit 1
}

function Find-Python {
    $candidates = [System.Collections.Generic.List[string]]::new()

    # An explicit override wins, so CI can pin an interpreter.
    $override = [Environment]::GetEnvironmentVariable('WIN32ZIG_PYTHON', 'Process')
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        $candidates.Add($override)
    }

    foreach ($commandName in @('python', 'python3', 'py')) {
        $command = Get-Command $commandName -ErrorAction SilentlyContinue
        if ($null -ne $command) { $candidates.Add($command.Source) }
    }

    foreach ($candidate in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and
            (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return $candidate
        }
    }
    return $null
}

$python = Find-Python
if ($null -eq $python) {
    [Console]::Error.WriteLine(
        'Python was not found. Install Python 3, put python on PATH, or set the WIN32ZIG_PYTHON environment variable to the interpreter path.')
    exit 2
}

& $python $validatorPath $schemaPath $manifestPath $recordsPath
$pythonExit = $LASTEXITCODE
if ($pythonExit -ne 0) { exit $pythonExit }
Write-Output 'IR v2 schema validation passed.'
exit 0
