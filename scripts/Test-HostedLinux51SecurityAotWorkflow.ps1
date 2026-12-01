[CmdletBinding()]
param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$contract = Join-Path $repo 'packaging/runtime/runtime-hosted-linux-security-aot-preview.json'
$schema = Join-Path $repo 'packaging/runtime/runtime-hosted-linux-security-aot-preview.schema.json'
if (-not (Test-Json -LiteralPath $contract -SchemaFile $schema -ErrorAction Stop)) { throw 'Security AOT contract schema drift.' }
$contract = Join-Path $repo 'packaging/runtime/runtime-hosted-linux-security-refresh-aot-preview.json'
$schema = Join-Path $repo 'packaging/runtime/runtime-hosted-linux-security-refresh-aot-preview.schema.json'
if (-not (Test-Json -LiteralPath $contract -SchemaFile $schema -ErrorAction Stop)) { throw 'Refreshed security AOT contract schema drift.' }
$python = Get-Command python3,python -CommandType Application -ErrorAction SilentlyContinue | Where-Object { $_.Source -notmatch '[\\/]WindowsApps[\\/]' } | Select-Object -First 1
$executable = if ($null -ne $python) { $python.Source } elseif ($IsWindows) { Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe' }
if (-not $executable -or -not (Test-Path -LiteralPath $executable)) { throw 'Python 3 is required.' }
& $executable (Join-Path $repo 'scripts/Test-HostedLinux51SecurityAotWorkflow.py') --repository-root $repo
if ($LASTEXITCODE -ne 0) { throw 'Security AOT workflow verification failed.' }
