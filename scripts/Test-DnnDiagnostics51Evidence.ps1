param([string]$RepositoryRoot=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$repo=(Resolve-Path -LiteralPath $RepositoryRoot).Path
$record=Join-Path $repo 'packaging/dnn/diagnostics-5.1.0-evidence.json'
$schema=Join-Path $repo 'packaging/dnn/diagnostics-5.1.0-evidence.schema.json'
if(-not(Test-Json -LiteralPath $record -SchemaFile $schema -ErrorAction Stop)){throw 'DNN diagnostic evidence schema failed'}
if($IsWindows){
 $python=Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe'
 if(-not(Test-Path -LiteralPath $python)){ $python='python' }
}else{$python='python3'}
$env:PYTHONDONTWRITEBYTECODE='1'
& $python (Join-Path $repo 'scripts/DnnDiagnostics51Evidence.py') --repository-root $repo
if($LASTEXITCODE -ne 0){throw 'DNN diagnostic evidence validation failed'}
