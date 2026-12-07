param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$python = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue | Where-Object { $_.Source -notmatch '[\\/]WindowsApps[\\/]' } | Select-Object -First 1
$executable = if ($null -ne $python) { $python.Source } elseif ($IsWindows) { Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe' }
if (-not $executable -or -not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw 'Python 3 is required.' }
& $executable (Join-Path $repo 'scripts/Test-Android51PreviewWorkflow.py') --repository-root $repo
if ($LASTEXITCODE -ne 0) { throw 'Android preview workflow validation failed.' }
& (Join-Path $PSScriptRoot 'Test-Android51ToolchainSetup.ps1') -RepositoryRoot $repo
& (Join-Path $PSScriptRoot 'Test-Android51SmokeCompilation.ps1') -RepositoryRoot $repo
& (Join-Path $PSScriptRoot 'Test-Android51Arm64BuildWorkflow.ps1') -RepositoryRoot $repo
& (Join-Path $PSScriptRoot 'Test-Android51Arm32BuildWorkflow.ps1') -RepositoryRoot $repo
