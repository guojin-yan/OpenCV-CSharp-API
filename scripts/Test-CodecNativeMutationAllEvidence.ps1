param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$mutationEvidenceRoot = (Resolve-Path -LiteralPath $RepositoryRoot).Path
& (Join-Path $PSScriptRoot 'Test-CodecNativeMutationEvidence.ps1') -RepositoryRoot $mutationEvidenceRoot
& (Join-Path $PSScriptRoot 'Test-CodecNativeMutation51Evidence.ps1') -RepositoryRoot $mutationEvidenceRoot
