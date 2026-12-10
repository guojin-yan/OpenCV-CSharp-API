function Get-DnnDetection51LimitNames {
    return @('stableApiPromoted', 'nativeRebuilt', 'upstreamModelHandleBound', 'cropLetterboxSupported', 'otherDetectionSchemasInferred', 'gpuNpuValidated', 'quantizationValidated', 'arbitraryModelAccuracyProven',
        'allRidsValidated', 'allTfmsNativeExecuted', 'producerIsolationClaimed', 'completeCurrentInvariantSuiteClaimed',
        'finalSbomApproved', 'publicationAllowed')
}

function New-DnnDetection51CloseoutScope {
    param([Parameter(Mandatory)][string]$RepositoryRoot)

    $relative = 'packaging/dnn/detection-5.1.0-evidence.json'
    $text = [IO.File]::ReadAllText((Join-Path $RepositoryRoot $relative))
    $receipt = $text | ConvertFrom-Json
    if ($receipt.status -cne 'verified-cpu-onnx-detection-preview') {
        throw 'Detection receipt must identify the verified CPU ONNX preview.'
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

function Test-DnnDetection51ObjectShape {
    param([AllowNull()][object]$Value, [Parameter(Mandatory)][string[]]$Names)
    if ($Value -isnot [pscustomobject]) { return $false }
    $actual = @($Value.PSObject.Properties | ForEach-Object { $_.Name })
    return $actual.Count -eq $Names.Count -and @($actual | Where-Object { $Names -cnotcontains $_ }).Count -eq 0
}

function Get-DnnDetection51CloseoutIssues {
    param([AllowNull()][object]$Scope, [Parameter(Mandatory)][string]$RepositoryRoot)

    $fields = @('Evidence', 'ImplementationCommit', 'ManagedPackageSha256', 'PreviewValidated', 'Limits')
    if (-not (Test-DnnDetection51ObjectShape -Value $Scope -Names $fields)) {
        return 'Final closeout detection preview scope must contain exactly the required fields'
    }
    $expected = New-DnnDetection51CloseoutScope -RepositoryRoot $RepositoryRoot
    $implementation = 'd8eaddddd72915ebedc36feb7df22993070c3e12'
    $package = '1fa78844a9b16c4288f18c912af68436a9e0524da628bcb38a940988472b4432'
    if ($Scope.ImplementationCommit -isnot [string] -or $Scope.ImplementationCommit -cne $implementation -or
        $expected.ImplementationCommit -cne $implementation) {
        'Final closeout detection preview scope must retain the measured implementation commit'
    }
    if ($Scope.ManagedPackageSha256 -isnot [string] -or $Scope.ManagedPackageSha256 -cne $package -or
        $expected.ManagedPackageSha256 -cne $package) {
        'Final closeout detection preview scope must retain the measured managed package'
    }
    if ($Scope.PreviewValidated -isnot [bool] -or -not $Scope.PreviewValidated) {
        'Final closeout detection preview scope must explicitly validate the preview'
    }
    if (-not (Test-DnnDetection51ObjectShape -Value $Scope.Evidence -Names @('Path', 'Length', 'Sha256'))) {
        'Final closeout detection preview scope must bind complete receipt evidence'
    }
    elseif ($Scope.Evidence.Path -isnot [string] -or $Scope.Evidence.Path -cne $expected.Evidence.Path -or
        $Scope.Evidence.Sha256 -isnot [string] -or $Scope.Evidence.Sha256 -cne $expected.Evidence.Sha256 -or
        ($Scope.Evidence.Length -isnot [int] -and $Scope.Evidence.Length -isnot [long]) -or
        $Scope.Evidence.Length -ne $expected.Evidence.Length) {
        'Final closeout detection preview scope receipt path, length or digest differs'
    }
    $limits = @(Get-DnnDetection51LimitNames)
    if (-not (Test-DnnDetection51ObjectShape -Value $Scope.Limits -Names $limits) -or
        -not (Test-DnnDetection51ObjectShape -Value $expected.Limits -Names $limits)) {
        'Final closeout detection preview scope must retain every measured limit'
        return
    }
    foreach ($name in $limits) {
        if ($Scope.Limits.$name -isnot [bool] -or $Scope.Limits.$name -or
            $expected.Limits.$name -isnot [bool] -or $expected.Limits.$name) {
            "Final closeout detection preview scope cannot promote or coerce limit: $name"
        }
    }
}
