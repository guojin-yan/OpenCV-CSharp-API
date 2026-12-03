param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [switch]$RequireArtifacts
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$prefix = 'packaging/release/opencv-5.1.0-hosted-fedora-security-evidence'
if (-not (Test-Json -LiteralPath (Join-Path $repo "$prefix.json") -SchemaFile (Join-Path $repo "$prefix.schema.json") -ErrorAction Stop)) { throw 'Hosted Fedora evidence schema differs.' }
$python = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue |
    Where-Object { $_.Source -notmatch '[\\/]WindowsApps[\\/]' } | Select-Object -First 1
$executable = if ($null -ne $python) { $python.Source } elseif ($IsWindows) { Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe' }
if (-not $executable -or -not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw 'Python 3 is required.' }
$arguments = @((Join-Path $repo 'scripts/Test-HostedFedora51SecurityEvidence.py'), '--repository-root', $repo)
if ($RequireArtifacts) { $arguments += '--require-artifacts' }
& $executable @arguments
if ($LASTEXITCODE -ne 0) { throw 'Hosted Fedora security evidence verification failed.' }
