param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$classificationGateRoot = (Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $classificationGateRoot 'scripts/DnnClassification51Closeout.Common.ps1')
$classificationScope = New-DnnClassification51CloseoutScope -RepositoryRoot $classificationGateRoot
if (@(Get-DnnClassification51CloseoutIssues -Scope $classificationScope -RepositoryRoot $classificationGateRoot).Count -ne 0) {
    throw 'The actual classification receipt did not produce a valid closeout scope.'
}
$classificationRejections = [System.Collections.Generic.List[string]]::new()
function Assert-ClassificationScopeRejected {
    param([string]$Name, [scriptblock]$Mutation)
    $changed = $classificationScope | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    & $Mutation $changed
    $issues = @(Get-DnnClassification51CloseoutIssues -Scope $changed -RepositoryRoot $classificationGateRoot)
    if ($issues.Count -eq 0 -or @($issues | Where-Object { $_ -like '*classification preview scope*' }).Count -ne $issues.Count) {
        throw "Classification scope mutation accepted or rejected for the wrong reason: $Name"
    }
    $classificationRejections.Add($Name)
}
foreach ($field in @('Evidence', 'ImplementationCommit', 'ManagedPackageSha256', 'PreviewValidated', 'Limits')) {
    Assert-ClassificationScopeRejected "missing $field" { param($scope) $scope.PSObject.Properties.Remove($field) }
}
Assert-ClassificationScopeRejected 'unknown top-level claim' { param($scope) $scope | Add-Member UnreviewedClaim $false }
Assert-ClassificationScopeRejected 'wrong implementation' { param($scope) $scope.ImplementationCommit = '0' * 40 }
Assert-ClassificationScopeRejected 'non-string implementation' { param($scope) $scope.ImplementationCommit = 123 }
Assert-ClassificationScopeRejected 'wrong package' { param($scope) $scope.ManagedPackageSha256 = '0' * 64 }
Assert-ClassificationScopeRejected 'preview removed' { param($scope) $scope.PreviewValidated = $false }
Assert-ClassificationScopeRejected 'string preview boolean' { param($scope) $scope.PreviewValidated = 'true' }
Assert-ClassificationScopeRejected 'null receipt binding' { param($scope) $scope.Evidence = $null }
Assert-ClassificationScopeRejected 'receipt path' { param($scope) $scope.Evidence.Path = 'packaging/other-evidence.json' }
Assert-ClassificationScopeRejected 'receipt digest' { param($scope) $scope.Evidence.Sha256 = '0' * 64 }
Assert-ClassificationScopeRejected 'receipt length' { param($scope) $scope.Evidence.Length++ }
Assert-ClassificationScopeRejected 'string receipt length' { param($scope) $scope.Evidence.Length = [string]$scope.Evidence.Length }
Assert-ClassificationScopeRejected 'extra receipt member' { param($scope) $scope.Evidence | Add-Member Optional $false }
foreach ($field in @('Path', 'Length', 'Sha256')) {
    Assert-ClassificationScopeRejected "missing receipt $field" { param($scope) $scope.Evidence.PSObject.Properties.Remove($field) }
}
foreach ($limit in @(Get-DnnClassification51LimitNames)) {
    Assert-ClassificationScopeRejected "promoted $limit" { param($scope) $scope.Limits.$limit = $true }
    Assert-ClassificationScopeRejected "missing $limit" { param($scope) $scope.Limits.PSObject.Properties.Remove($limit) }
    Assert-ClassificationScopeRejected "string $limit" { param($scope) $scope.Limits.$limit = 'false' }
}
Assert-ClassificationScopeRejected 'null limits' { param($scope) $scope.Limits = $null }
Assert-ClassificationScopeRejected 'empty limits' { param($scope) $scope.Limits = [pscustomobject]@{} }
Assert-ClassificationScopeRejected 'extra limit' { param($scope) $scope.Limits | Add-Member HiddenPromotion $false }
foreach ($invalidScope in @($null, 'preview', @())) {
    if (@(Get-DnnClassification51CloseoutIssues -Scope $invalidScope -RepositoryRoot $classificationGateRoot).Count -eq 0) {
        throw 'A missing or non-object classification scope was accepted.'
    }
    $classificationRejections.Add('missing or non-object scope')
}
$classificationCloseout = Get-Content -LiteralPath (Join-Path $classificationGateRoot 'packaging/release/local-release-candidate-closeout.json') -Raw | ConvertFrom-Json
$classificationScopeProperty = $classificationCloseout.RevisionValidation.PSObject.Properties['CurrentDnnClassification51']
if ($null -eq $classificationScopeProperty -or
    @(Get-DnnClassification51CloseoutIssues -Scope $classificationScopeProperty.Value -RepositoryRoot $classificationGateRoot).Count -ne 0) {
    throw 'The retained final closeout record must contain the validated classification scope.'
}
Write-Host "DNN_CLASSIFICATION_RELEASE_GATE_OK negative_fixtures=$($classificationRejections.Count) measured_limits=14 stable=false publication=false"
