[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [switch]$RequireArtifacts,
    [string]$PythonExecutable = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$schema = Join-Path $repo 'packaging/release/opencv-5.1.0-windows-components-evidence.schema.json'
$json = [IO.File]::ReadAllText((Join-Path $repo 'packaging/release/opencv-5.1.0-windows-components-evidence.json'))
if (-not (Test-Json -Json $json -SchemaFile $schema -ErrorAction SilentlyContinue)) { throw 'Windows component evidence schema drifted.' }
$python = $PythonExecutable
if ([string]::IsNullOrWhiteSpace($python)) {
    $command = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -notmatch '[\\/]WindowsApps[\\/]' } | Select-Object -First 1
    if ($null -ne $command) { $python = $command.Source }
    elseif ($IsWindows) { $python = Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe' }
}
if ([string]::IsNullOrWhiteSpace($python) -or -not (Test-Path -LiteralPath $python -PathType Leaf)) {
    throw 'Python 3 was not found. Put it on PATH or pass -PythonExecutable.'
}
$arguments = @((Join-Path $repo 'scripts/Test-Windows51ComponentEvidence.py'), '--repository-root', $repo)
if ($RequireArtifacts) { $arguments += '--require-artifacts' }
& $python @arguments
if ($LASTEXITCODE -ne 0) { throw 'Windows component provenance verification failed.' }
$record = $json | ConvertFrom-Json -AsHashtable
$fixtures = [ordered]@{
    'wrong revision' = { param($r) $r.openCvVersion = '5.0.0' }
    'wrong hosted run' = { param($r) $r.buildRunId = 1 }
    'profile omitted' = { param($r) $r.variants = @($r.variants[0]) }
    'reference omitted' = { param($r) $r.references = @($r.references[0]) }
    'retained archive omitted' = { param($r) $r.retainedFiles = @($r.retainedFiles[0]) }
}
foreach ($limit in $record.limits.Keys) {
    $name = $limit
    $fixtures["premature $name"] = { param($r) $r.limits[$name] = $true }.GetNewClosure()
}
foreach ($fixture in $fixtures.GetEnumerator()) {
    $mutant = $json | ConvertFrom-Json -AsHashtable
    & $fixture.Value $mutant
    if (Test-Json -Json ($mutant | ConvertTo-Json -Depth 100 -Compress) -SchemaFile $schema -ErrorAction SilentlyContinue) {
        throw "Component schema accepted tampering: $($fixture.Key)"
    }
}
Write-Host "WINDOWS_51_COMPONENT_SCHEMA_OK negative_fixtures=$($fixtures.Count)"
