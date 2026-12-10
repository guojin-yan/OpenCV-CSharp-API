function Get-DnnClassification51LimitNames {
    return @('stableApiPromoted', 'nativeRebuilt', 'upstreamModelHandleBound', 'detectionImplemented',
        'segmentationImplemented', 'gpuNpuValidated', 'quantizationValidated', 'arbitraryModelAccuracyProven',
        'allRidsValidated', 'allTfmsNativeExecuted', 'producerIsolationClaimed', 'completeCurrentInvariantSuiteClaimed',
        'finalSbomApproved', 'publicationAllowed')
}

function New-DnnClassification51CloseoutScope {
    param([Parameter(Mandatory)][string]$RepositoryRoot)

    $relative = 'packaging/dnn/classification-5.1.0-evidence.json'
    $text = [IO.File]::ReadAllText((Join-Path $RepositoryRoot $relative))
    $receipt = $text | ConvertFrom-Json
    if ($receipt.status -cne 'verified-cpu-onnx-classification-preview') {
        throw 'Classification receipt must identify the verified CPU ONNX preview.'
    }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes((($text.Replace("`r`n", "`n").Replace("`r", "`n")).TrimEnd()) + "`n")
    return [pscustomobject][ordered]@{
        Evidence = [pscustomobject][ordered]@{
            Path = $relative
            Length = $bytes.Length
            Sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        }
        ImplementationCommit = $receipt.implementationCommit
        ManagedPackageSha256 = $receipt.managedPackage.sha256
        PreviewValidated = $true
        Limits = $receipt.limits
    }
}

function Test-DnnClassification51ObjectShape {
    param([AllowNull()][object]$Value, [Parameter(Mandatory)][string[]]$Names)
    if ($Value -isnot [pscustomobject]) { return $false }
    $actual = @($Value.PSObject.Properties | ForEach-Object { $_.Name })
    return $actual.Count -eq $Names.Count -and @($actual | Where-Object { $Names -cnotcontains $_ }).Count -eq 0
}

function Get-DnnClassification51CloseoutIssues {
    param([AllowNull()][object]$Scope, [Parameter(Mandatory)][string]$RepositoryRoot)

    $fields = @('Evidence', 'ImplementationCommit', 'ManagedPackageSha256', 'PreviewValidated', 'Limits')
    if (-not (Test-DnnClassification51ObjectShape -Value $Scope -Names $fields)) {
        return 'Final closeout classification preview scope must contain exactly the required fields'
    }
    $expected = New-DnnClassification51CloseoutScope -RepositoryRoot $RepositoryRoot
    $implementation = 'e72569cdb524f60f2ec4b82ae4ed3748803c118a'
    $package = 'ea7ca1308d2c027c59544a8231c9e9974a14a90fc393939fac64187d7adca4ac'
    if ($Scope.ImplementationCommit -isnot [string] -or $Scope.ImplementationCommit -cne $implementation -or
        $expected.ImplementationCommit -cne $implementation) {
        'Final closeout classification preview scope must retain the measured implementation commit'
    }
    if ($Scope.ManagedPackageSha256 -isnot [string] -or $Scope.ManagedPackageSha256 -cne $package -or
        $expected.ManagedPackageSha256 -cne $package) {
        'Final closeout classification preview scope must retain the measured managed package'
    }
    if ($Scope.PreviewValidated -isnot [bool] -or -not $Scope.PreviewValidated) {
        'Final closeout classification preview scope must explicitly validate the preview'
    }
    if (-not (Test-DnnClassification51ObjectShape -Value $Scope.Evidence -Names @('Path', 'Length', 'Sha256'))) {
        'Final closeout classification preview scope must bind complete receipt evidence'
    }
    elseif ($Scope.Evidence.Path -isnot [string] -or $Scope.Evidence.Path -cne $expected.Evidence.Path -or
        $Scope.Evidence.Sha256 -isnot [string] -or $Scope.Evidence.Sha256 -cne $expected.Evidence.Sha256 -or
        ($Scope.Evidence.Length -isnot [int] -and $Scope.Evidence.Length -isnot [long]) -or
        $Scope.Evidence.Length -ne $expected.Evidence.Length) {
        'Final closeout classification preview scope receipt path, length or digest differs'
    }
    $limits = @(Get-DnnClassification51LimitNames)
    if (-not (Test-DnnClassification51ObjectShape -Value $Scope.Limits -Names $limits) -or
        -not (Test-DnnClassification51ObjectShape -Value $expected.Limits -Names $limits)) {
        'Final closeout classification preview scope must retain every measured limit'
        return
    }
    foreach ($name in $limits) {
        if ($Scope.Limits.$name -isnot [bool] -or $Scope.Limits.$name -or
            $expected.Limits.$name -isnot [bool] -or $expected.Limits.$name) {
            "Final closeout classification preview scope cannot promote or coerce limit: $name"
        }
    }
}
