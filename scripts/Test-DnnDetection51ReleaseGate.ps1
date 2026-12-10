param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$detectionGateRoot = (Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $detectionGateRoot 'scripts/DnnDetection51Closeout.Common.ps1')
$detectionScope = New-DnnDetection51CloseoutScope -RepositoryRoot $detectionGateRoot
if (@(Get-DnnDetection51CloseoutIssues -Scope $detectionScope -RepositoryRoot $detectionGateRoot).Count -ne 0) {
    throw 'The actual detection receipt did not produce a valid closeout scope.'
}
$detectionRejections = [System.Collections.Generic.List[string]]::new()
function Assert-DetectionScopeRejected {
    param([string]$Name, [scriptblock]$Mutation)
    $changed = $detectionScope | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    & $Mutation $changed
    $issues = @(Get-DnnDetection51CloseoutIssues -Scope $changed -RepositoryRoot $detectionGateRoot)
    if ($issues.Count -eq 0 -or @($issues | Where-Object { $_ -like '*detection preview scope*' }).Count -ne $issues.Count) {
        throw "Detection scope mutation accepted or rejected for the wrong reason: $Name"
    }
    $detectionRejections.Add($Name)
}
foreach ($field in @('Evidence', 'ImplementationCommit', 'ManagedPackageSha256', 'PreviewValidated', 'Limits')) {
    Assert-DetectionScopeRejected "missing $field" { param($scope) $scope.PSObject.Properties.Remove($field) }
}
Assert-DetectionScopeRejected 'unknown top-level claim' { param($scope) $scope | Add-Member UnreviewedClaim $false }
Assert-DetectionScopeRejected 'wrong implementation' { param($scope) $scope.ImplementationCommit = '0' * 40 }
Assert-DetectionScopeRejected 'non-string implementation' { param($scope) $scope.ImplementationCommit = 123 }
Assert-DetectionScopeRejected 'wrong package' { param($scope) $scope.ManagedPackageSha256 = '0' * 64 }
Assert-DetectionScopeRejected 'preview removed' { param($scope) $scope.PreviewValidated = $false }
Assert-DetectionScopeRejected 'string preview boolean' { param($scope) $scope.PreviewValidated = 'true' }
Assert-DetectionScopeRejected 'null receipt binding' { param($scope) $scope.Evidence = $null }
Assert-DetectionScopeRejected 'receipt path' { param($scope) $scope.Evidence.Path = 'packaging/other-evidence.json' }
Assert-DetectionScopeRejected 'receipt digest' { param($scope) $scope.Evidence.Sha256 = '0' * 64 }
Assert-DetectionScopeRejected 'receipt length' { param($scope) $scope.Evidence.Length++ }
Assert-DetectionScopeRejected 'string receipt length' { param($scope) $scope.Evidence.Length = [string]$scope.Evidence.Length }
Assert-DetectionScopeRejected 'extra receipt member' { param($scope) $scope.Evidence | Add-Member Optional $false }
foreach ($field in @('Path', 'Length', 'Sha256')) {
    Assert-DetectionScopeRejected "missing receipt $field" { param($scope) $scope.Evidence.PSObject.Properties.Remove($field) }
}
foreach ($limit in @(Get-DnnDetection51LimitNames)) {
    Assert-DetectionScopeRejected "promoted $limit" { param($scope) $scope.Limits.$limit = $true }
    Assert-DetectionScopeRejected "missing $limit" { param($scope) $scope.Limits.PSObject.Properties.Remove($limit) }
    Assert-DetectionScopeRejected "string $limit" { param($scope) $scope.Limits.$limit = 'false' }
}
Assert-DetectionScopeRejected 'null limits' { param($scope) $scope.Limits = $null }
Assert-DetectionScopeRejected 'empty limits' { param($scope) $scope.Limits = [pscustomobject]@{} }
Assert-DetectionScopeRejected 'extra limit' { param($scope) $scope.Limits | Add-Member HiddenPromotion $false }
foreach ($invalidScope in @($null, 'preview', @())) {
    if (@(Get-DnnDetection51CloseoutIssues -Scope $invalidScope -RepositoryRoot $detectionGateRoot).Count -eq 0) {
        throw 'A missing or non-object detection scope was accepted.'
    }
    $detectionRejections.Add('missing or non-object scope')
}
$detectionCloseout = Get-Content -LiteralPath (Join-Path $detectionGateRoot 'packaging/release/local-release-candidate-closeout.json') -Raw | ConvertFrom-Json
$detectionScopeProperty = $detectionCloseout.RevisionValidation.PSObject.Properties['CurrentDnnDetection51']
if ($null -eq $detectionScopeProperty -or
    @(Get-DnnDetection51CloseoutIssues -Scope $detectionScopeProperty.Value -RepositoryRoot $detectionGateRoot).Count -ne 0) {
    throw 'The retained final closeout record must contain the validated detection scope.'
}
Write-Host "DNN_DETECTION_RELEASE_GATE_OK negative_fixtures=$($detectionRejections.Count) measured_limits=14 stable=false publication=false"
