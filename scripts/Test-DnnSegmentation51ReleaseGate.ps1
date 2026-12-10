param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$segmentationGateRoot = (Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $segmentationGateRoot 'scripts/DnnSegmentation51Closeout.Common.ps1')
$segmentationScope = New-DnnSegmentation51CloseoutScope -RepositoryRoot $segmentationGateRoot
if (@(Get-DnnSegmentation51CloseoutIssues -Scope $segmentationScope -RepositoryRoot $segmentationGateRoot).Count -ne 0) {
    throw 'The actual segmentation receipt did not produce a valid closeout scope.'
}
$segmentationRejections = [System.Collections.Generic.List[string]]::new()
function Assert-SegmentationScopeRejected {
    param([string]$Name, [scriptblock]$Mutation)
    $changed = $segmentationScope | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    & $Mutation $changed
    $issues = @(Get-DnnSegmentation51CloseoutIssues -Scope $changed -RepositoryRoot $segmentationGateRoot)
    if ($issues.Count -eq 0 -or @($issues | Where-Object { $_ -like '*segmentation preview scope*' }).Count -ne $issues.Count) {
        throw "Segmentation scope mutation accepted or rejected for the wrong reason: $Name"
    }
    $segmentationRejections.Add($Name)
}
foreach ($field in @('Evidence', 'ImplementationCommit', 'ManagedPackageSha256', 'PreviewValidated', 'Limits')) {
    Assert-SegmentationScopeRejected "missing $field" { param($scope) $scope.PSObject.Properties.Remove($field) }
}
Assert-SegmentationScopeRejected 'unknown top-level claim' { param($scope) $scope | Add-Member UnreviewedClaim $false }
Assert-SegmentationScopeRejected 'wrong implementation' { param($scope) $scope.ImplementationCommit = '0' * 40 }
Assert-SegmentationScopeRejected 'non-string implementation' { param($scope) $scope.ImplementationCommit = 123 }
Assert-SegmentationScopeRejected 'wrong package' { param($scope) $scope.ManagedPackageSha256 = '0' * 64 }
Assert-SegmentationScopeRejected 'preview removed' { param($scope) $scope.PreviewValidated = $false }
Assert-SegmentationScopeRejected 'string preview boolean' { param($scope) $scope.PreviewValidated = 'true' }
Assert-SegmentationScopeRejected 'null receipt binding' { param($scope) $scope.Evidence = $null }
Assert-SegmentationScopeRejected 'receipt path' { param($scope) $scope.Evidence.Path = 'packaging/other-evidence.json' }
Assert-SegmentationScopeRejected 'receipt digest' { param($scope) $scope.Evidence.Sha256 = '0' * 64 }
Assert-SegmentationScopeRejected 'receipt length' { param($scope) $scope.Evidence.Length++ }
Assert-SegmentationScopeRejected 'string receipt length' { param($scope) $scope.Evidence.Length = [string]$scope.Evidence.Length }
Assert-SegmentationScopeRejected 'extra receipt member' { param($scope) $scope.Evidence | Add-Member Optional $false }
foreach ($field in @('Path', 'Length', 'Sha256')) {
    Assert-SegmentationScopeRejected "missing receipt $field" { param($scope) $scope.Evidence.PSObject.Properties.Remove($field) }
}
foreach ($limit in @(Get-DnnSegmentation51LimitNames)) {
    Assert-SegmentationScopeRejected "promoted $limit" { param($scope) $scope.Limits.$limit = $true }
    Assert-SegmentationScopeRejected "missing $limit" { param($scope) $scope.Limits.PSObject.Properties.Remove($limit) }
    Assert-SegmentationScopeRejected "string $limit" { param($scope) $scope.Limits.$limit = 'false' }
}
Assert-SegmentationScopeRejected 'null limits' { param($scope) $scope.Limits = $null }
Assert-SegmentationScopeRejected 'empty limits' { param($scope) $scope.Limits = [pscustomobject]@{} }
Assert-SegmentationScopeRejected 'extra limit' { param($scope) $scope.Limits | Add-Member HiddenPromotion $false }
foreach ($invalidScope in @($null, 'preview', @())) {
    if (@(Get-DnnSegmentation51CloseoutIssues -Scope $invalidScope -RepositoryRoot $segmentationGateRoot).Count -eq 0) {
        throw 'A missing or non-object segmentation scope was accepted.'
    }
    $segmentationRejections.Add('missing or non-object scope')
}
$segmentationCloseout = Get-Content -LiteralPath (Join-Path $segmentationGateRoot 'packaging/release/local-release-candidate-closeout.json') -Raw | ConvertFrom-Json
$segmentationScopeProperty = $segmentationCloseout.RevisionValidation.PSObject.Properties['CurrentDnnSegmentation51']
if ($null -eq $segmentationScopeProperty -or
    @(Get-DnnSegmentation51CloseoutIssues -Scope $segmentationScopeProperty.Value -RepositoryRoot $segmentationGateRoot).Count -ne 0) {
    throw 'The retained final closeout record must contain the validated segmentation scope.'
}
Write-Host "DNN_SEGMENTATION_RELEASE_GATE_OK negative_fixtures=$($segmentationRejections.Count) measured_limits=15 stable=false publication=false"
