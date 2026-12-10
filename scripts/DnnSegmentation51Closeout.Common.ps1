function Get-DnnSegmentation51LimitNames {
    return @('stableApiPromoted', 'nativeRebuilt', 'upstreamModelHandleBound', 'detectionImplemented',
        'cropLetterboxInversionImplemented', 'automaticMaskResizeImplemented', 'gpuNpuValidated', 'quantizationValidated', 'arbitraryModelAccuracyProven',
        'allRidsValidated', 'allTfmsNativeExecuted', 'producerIsolationClaimed', 'completeCurrentInvariantSuiteClaimed',
        'finalSbomApproved', 'publicationAllowed')
}

function New-DnnSegmentation51CloseoutScope {
    param([Parameter(Mandatory)][string]$RepositoryRoot)

    $relative = 'packaging/dnn/segmentation-5.1.0-evidence.json'
    $text = [IO.File]::ReadAllText((Join-Path $RepositoryRoot $relative))
    $receipt = $text | ConvertFrom-Json
    if ($receipt.status -cne 'verified-cpu-onnx-segmentation-preview') {
        throw 'Segmentation receipt must identify the verified CPU ONNX preview.'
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

function Test-DnnSegmentation51ObjectShape {
    param([AllowNull()][object]$Value, [Parameter(Mandatory)][string[]]$Names)
    if ($Value -isnot [pscustomobject]) { return $false }
    $actual = @($Value.PSObject.Properties | ForEach-Object { $_.Name })
    return $actual.Count -eq $Names.Count -and @($actual | Where-Object { $Names -cnotcontains $_ }).Count -eq 0
}

function Get-DnnSegmentation51CloseoutIssues {
    param([AllowNull()][object]$Scope, [Parameter(Mandatory)][string]$RepositoryRoot)

    $fields = @('Evidence', 'ImplementationCommit', 'ManagedPackageSha256', 'PreviewValidated', 'Limits')
    if (-not (Test-DnnSegmentation51ObjectShape -Value $Scope -Names $fields)) {
        return 'Final closeout segmentation preview scope must contain exactly the required fields'
    }
    $expected = New-DnnSegmentation51CloseoutScope -RepositoryRoot $RepositoryRoot
    $implementation = '3a91dafd75fb5a924cccc7205af0e278670717ec'
    $package = '7cb631b3ffed61d483cf67b838844f9400e6ce86753cce0ce6b276093424c97c'
    if ($Scope.ImplementationCommit -isnot [string] -or $Scope.ImplementationCommit -cne $implementation -or
        $expected.ImplementationCommit -cne $implementation) {
        'Final closeout segmentation preview scope must retain the measured implementation commit'
    }
    if ($Scope.ManagedPackageSha256 -isnot [string] -or $Scope.ManagedPackageSha256 -cne $package -or
        $expected.ManagedPackageSha256 -cne $package) {
        'Final closeout segmentation preview scope must retain the measured managed package'
    }
    if ($Scope.PreviewValidated -isnot [bool] -or -not $Scope.PreviewValidated) {
        'Final closeout segmentation preview scope must explicitly validate the preview'
    }
    if (-not (Test-DnnSegmentation51ObjectShape -Value $Scope.Evidence -Names @('Path', 'Length', 'Sha256'))) {
        'Final closeout segmentation preview scope must bind complete receipt evidence'
    }
    elseif ($Scope.Evidence.Path -isnot [string] -or $Scope.Evidence.Path -cne $expected.Evidence.Path -or
        $Scope.Evidence.Sha256 -isnot [string] -or $Scope.Evidence.Sha256 -cne $expected.Evidence.Sha256 -or
        ($Scope.Evidence.Length -isnot [int] -and $Scope.Evidence.Length -isnot [long]) -or
        $Scope.Evidence.Length -ne $expected.Evidence.Length) {
        'Final closeout segmentation preview scope receipt path, length or digest differs'
    }
    $limits = @(Get-DnnSegmentation51LimitNames)
    if (-not (Test-DnnSegmentation51ObjectShape -Value $Scope.Limits -Names $limits) -or
        -not (Test-DnnSegmentation51ObjectShape -Value $expected.Limits -Names $limits)) {
        'Final closeout segmentation preview scope must retain every measured limit'
        return
    }
    foreach ($name in $limits) {
        if ($Scope.Limits.$name -isnot [bool] -or $Scope.Limits.$name -or
            $expected.Limits.$name -isnot [bool] -or $expected.Limits.$name) {
            "Final closeout segmentation preview scope cannot promote or coerce limit: $name"
        }
    }
}
