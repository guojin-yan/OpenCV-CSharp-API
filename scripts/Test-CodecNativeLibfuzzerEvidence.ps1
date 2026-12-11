param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [string]$EvidencePath = 'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$python = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue |
    Where-Object { $_.Source -notmatch '[\\/]WindowsApps[\\/]' } |
    Select-Object -First 1
if ($null -eq $python) { throw 'Python 3 is required to validate retained OpenCV 5.1.0 native libFuzzer evidence.' }
$script = Join-Path $PSScriptRoot 'Test-CodecNativeLibfuzzerEvidence.py'
$arguments = @($script, '--repository-root', $repo, '--evidence', $EvidencePath)
& $python.Source @arguments
if ($LASTEXITCODE -ne 0) { throw 'OpenCV 5.1.0 native libFuzzer evidence validation failed.' }
