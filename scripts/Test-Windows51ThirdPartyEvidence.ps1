[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [switch]$RequireArtifacts,
    [string]$PythonExecutable = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$prefix = 'packaging/release/opencv-5.1.0-windows-thirdparty-evidence'
if (-not (Test-Json -LiteralPath (Join-Path $repo "$prefix.json") -SchemaFile (Join-Path $repo "$prefix.schema.json") -ErrorAction Stop)) {
    throw 'Windows third-party notice evidence schema drifted.'
}
$python = $PythonExecutable
if ([string]::IsNullOrWhiteSpace($python)) {
    $command = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -notmatch '[\\/]WindowsApps[\\/]' } | Select-Object -First 1
    if ($null -ne $command) { $python = $command.Source }
    elseif ($IsWindows) { $python = Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe' }
}
if ([string]::IsNullOrWhiteSpace($python) -or -not (Test-Path -LiteralPath $python -PathType Leaf)) { throw 'Python 3 is required; pass -PythonExecutable or add it to PATH.' }
$arguments = @((Join-Path $repo 'scripts/Test-Windows51ThirdPartyEvidence.py'), '--repository-root', $repo)
if ($RequireArtifacts) { $arguments += '--require-artifacts' }
& $python @arguments
if ($LASTEXITCODE -ne 0) { throw 'Windows third-party package notice verification failed.' }
