param([string]$RepositoryRoot=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$repo=(Resolve-Path -LiteralPath $RepositoryRoot).Path
$prefix='packaging/dnn/classification-5.1.0'
if(-not(Test-Json -LiteralPath (Join-Path $repo "$prefix-evidence.json") -SchemaFile (Join-Path $repo "$prefix-evidence.schema.json"))){throw 'Classification evidence schema differs.'}
$python=Get-Command python3,python -CommandType Application -ErrorAction SilentlyContinue | Where-Object {$_.Source -notmatch '[\\/]WindowsApps[\\/]'} | Select-Object -First 1
$executable=if($null -ne $python){$python.Source}elseif($IsWindows){Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe'}
if(-not $executable -or -not(Test-Path -LiteralPath $executable)){throw 'Python 3 is required.'}
& $executable (Join-Path $repo 'scripts/DnnClassification51Evidence.py') --repository-root $repo
if($LASTEXITCODE -ne 0){throw 'CPU classification preview evidence failed.'}
