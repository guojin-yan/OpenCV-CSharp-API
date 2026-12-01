[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ProducerRoot,
    [Parameter(Mandatory)][string]$OutputRoot,
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Windows51Security.Common.ps1')
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$root = (Resolve-Path -LiteralPath $ProducerRoot).Path
$snapshot = Read-Windows51SecuritySnapshot (Join-Path $root 'security')
$record = $snapshot.Record
$producer = Get-Content (Join-Path $root 'producer.json') -Raw | ConvertFrom-Json
$commit = ([string](& git -C $repo rev-parse HEAD)).Trim()
Assert-Windows51Security ($IsWindows -and $LASTEXITCODE -eq 0 -and $env:GITHUB_ACTIONS -ceq 'true' -and
    $env:GITHUB_REPOSITORY -ceq 'guojin-yan/OpenCV-CSharp-API' -and $record.sourceCommit -ceq $commit -and $commit -ceq $env:GITHUB_SHA -and
    $record.runId -ceq $env:GITHUB_RUN_ID -and $producer.sourceCommit -ceq $commit -and $producer.runId -ceq $record.runId -and
    $producer.rid -ceq $record.rid -and $producer.profile -ceq $record.profile -and
    ($producer.nativeFiles | ConvertTo-Json -Depth 8 -Compress) -ceq ($record.nativeFiles | ConvertTo-Json -Depth 8 -Compress) -and
    ($producer.packages | ConvertTo-Json -Depth 8 -Compress) -ceq ($record.packages | ConvertTo-Json -Depth 8 -Compress) -and
    (Get-Windows51SecurityHash (Join-Path $root 'producer.json')) -ceq $record.producer.sha256) 'Fresh security consumer source/run differs.'
foreach ($file in $record.sourceInputs) {
    Assert-Windows51Security ((Get-Windows51SecurityHash (Join-Path $repo $file.path)) -ceq $file.sha256) 'Fresh security consumer tooling differs.'
}
Assert-Windows51Security (-not (Test-Path -LiteralPath $OutputRoot)) 'Use a fresh security consumer output.'
[void][IO.Directory]::CreateDirectory($OutputRoot)
if ($record.profile -ceq 'full') {
    $expected = if ($record.rid -ceq 'win-arm64') { 'Arm64' } else { 'X64' }
    Assert-Windows51Security ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ceq $expected) 'Fresh probe runner architecture differs.'
    $binary = Join-Path $OutputRoot 'probe.exe'
    [IO.File]::WriteAllBytes($binary, $snapshot.Files['probe/probe.exe'])
    Invoke-Windows51SecurityProcess $binary @() $OutputRoot (Join-Path $OutputRoot 'execute') 15
    $result = Get-Content (Join-Path $OutputRoot 'execute.stdout.log') -Raw | ConvertFrom-Json
    Assert-Windows51FixedProbe $result
    Assert-Windows51Security ((Get-Item (Join-Path $OutputRoot 'execute.stderr.log')).Length -eq 0 -and
        ($result | ConvertTo-Json -Depth 20 -Compress) -ceq ($record.probe.result | ConvertTo-Json -Depth 20 -Compress)) 'Fresh probe execution differs.'
}
$receipt = [ordered]@{ schemaVersion = 1; status = 'verified-fresh-hosted-security-consumer'; rid = $record.rid; profile = $record.profile
    sourceCommit = $commit; runId = $record.runId; securityBuildSha256 = Get-Windows51SecurityHash (Join-Path $root 'security/build.json')
    producerSha256 = $record.producer.sha256; probeCases = $(if ($record.profile -ceq 'full') { 18 } else { 0 }); publicationAllowed = $false }
[IO.File]::WriteAllText((Join-Path $OutputRoot 'consumer.json'), (($receipt | ConvertTo-Json -Depth 8) + "`n"), [Text.UTF8Encoding]::new($false))
Write-Host "WINDOWS_51_SECURITY_CONSUMER_OK rid=$($record.rid) profile=$($record.profile) fixed_cases=$($receipt.probeCases) publication=false"
