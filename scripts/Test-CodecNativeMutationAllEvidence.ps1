param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$mutationEvidenceRoot = (Resolve-Path -LiteralPath $RepositoryRoot).Path
& (Join-Path $PSScriptRoot 'Test-CodecNativeMutationEvidence.ps1') -RepositoryRoot $mutationEvidenceRoot
& (Join-Path $PSScriptRoot 'Test-CodecNativeMutation51Evidence.ps1') -RepositoryRoot $mutationEvidenceRoot
& (Join-Path $PSScriptRoot 'Test-CodecNativeLibfuzzerWorkflow.ps1') -RepositoryRoot $mutationEvidenceRoot
$nativeLibfuzzerReceipt = Join-Path $mutationEvidenceRoot 'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json'
if (Test-Path -LiteralPath $nativeLibfuzzerReceipt -PathType Leaf) {
    & (Join-Path $PSScriptRoot 'Test-CodecNativeLibfuzzerEvidence.ps1') -RepositoryRoot $mutationEvidenceRoot
}
