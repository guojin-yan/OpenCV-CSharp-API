. (Join-Path $PSScriptRoot 'LocalPackageSbom51.Common.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-HostedWindows51SbomFile {
    param([string]$RepositoryRoot, [string]$Path, [switch]$Normalize)
    $absolute = Join-Path $RepositoryRoot $Path
    $bytes = if ($Normalize) {
        [Text.UTF8Encoding]::new($false).GetBytes((([IO.File]::ReadAllText($absolute) -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n")
    } else { [IO.File]::ReadAllBytes($absolute) }
    return [ordered]@{ path = $Path; bytes = $bytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
}

function Get-HostedWindows51SbomInputs {
    param([string]$RepositoryRoot)
    foreach ($path in @('scripts/New-ReleasePackageSbom.ps1', 'scripts/PackageVersion.ps1',
        'scripts/ModernApi51Evidence.Common.ps1', 'scripts/LocalPackageSbom51.Common.ps1',
        'scripts/HostedWindows51Sbom.Common.ps1', 'scripts/New-HostedWindows51PackageSbom.ps1',
        'scripts/Test-HostedWindows51PackageSbom.ps1', 'packaging/release/opencv-5.1.0-hosted-windows-sbom-evidence.schema.json')) {
        Get-HostedWindows51SbomFile -RepositoryRoot $RepositoryRoot -Path $path -Normalize
    }
}

function Get-HostedWindows51SbomBindings {
    param([string]$RepositoryRoot)
    $sources = [Collections.Generic.List[object]]::new()
    $packages = [Collections.Generic.List[object]]::new()
    foreach ($architecture in @('x64', 'arm64', 'x86')) {
        $rid = "win-$architecture"
        $relative = "packaging/runtime/opencv-5.1.0-hosted-windows-$architecture-evidence.json"
        $source = Get-Content -LiteralPath (Join-Path $RepositoryRoot $relative) -Raw | ConvertFrom-Json
        if ($source.rid -cne $rid -or $source.status -cne 'verified-hosted-preview-only' -or
            $source.openCvVersion -cne '5.1.0' -or $source.packageVersion -cne '5.1.0' -or
            -not $source.hosted -or $source.publicationAllowed -or $source.activeIdentityPromoted -or
            $source.run.conclusion -cne 'success' -or $source.run.sourceCommit -cne $source.executedSourceCommit) { throw 'Hosted Windows source evidence identity drifted.' }
        $sources.Add((Get-HostedWindows51SbomFile -RepositoryRoot $RepositoryRoot -Path $relative -Normalize))
        $profiles = if ($architecture -ceq 'x86') { @('full') } else { @('full', 'mini') }
        if ((@($source.variants.profile) -join '|') -cne ($profiles -join '|')) { throw 'Hosted Windows source profile inventory drifted.' }
        $managed = $null
        foreach ($variant in $source.variants) {
            $producerFile = Get-HostedWindows51SbomFile -RepositoryRoot $RepositoryRoot -Path $variant.producer.path
            if (($producerFile | ConvertTo-Json -Compress) -cne ($variant.producer | ConvertTo-Json -Compress)) { throw 'Retained producer bytes drifted.' }
            $producer = Get-Content -LiteralPath (Join-Path $RepositoryRoot $variant.producer.path) -Raw | ConvertFrom-Json
            if ($producer.sourceCommit -cne $source.executedSourceCommit -or $producer.rid -cne $rid -or
                $producer.profile -cne $variant.profile -or $producer.runId -ne $source.run.id -or
                @($variant.packages).Count -ne 2) { throw 'Hosted Windows producer identity drifted.' }
            foreach ($archive in $variant.packages) {
                $name = [IO.Path]::GetFileName($archive.path)
                $role = if ($name -ceq 'JYPPX.OpenCV.CSharp.API.5.1.0.nupkg') { 'managed' } else { [string]$variant.profile }
                $id = if ($role -ceq 'managed') { 'JYPPX.OpenCV.CSharp.API' } else { "JYPPX.OpenCV.runtime.$rid" + $(if ($role -ceq 'mini') { '.mini' } else { '' }) }
                $producerPackage = @($producer.packages | Where-Object path -CEQ $name)
                if ($name -cne "$id.5.1.0.nupkg" -or $producerPackage.Count -ne 1 -or
                    $producerPackage[0].sha256 -cne $archive.sha256 -or $producerPackage[0].bytes -ne $archive.bytes) { throw 'Hosted Windows archive binding drifted.' }
                if ($role -ceq 'managed' -and $null -ne $managed) {
                    if ($managed.sha256 -cne $archive.sha256 -or $managed.bytes -ne $archive.bytes) { throw 'Same-run managed archives differ between profiles.' }
                    $managed.artifactCopies += [string]$archive.path
                    continue
                }
                $row = [ordered]@{ rid = $rid; role = $role; sourceCommit = $source.executedSourceCommit; hostedRunId = $source.run.id
                    packageId = $id; fileName = $name; artifactCopies = @([string]$archive.path); bytes = [long]$archive.bytes; sha256 = $archive.sha256
                    payload = @() }
                if ($role -cne 'managed') { $row.payload = @($producer.nativeFiles) }
                $packages.Add($row)
                if ($role -ceq 'managed') { $managed = $row }
            }
        }
    }
    return @{ sources = @($sources); packages = @($packages) }
}

function Assert-HostedWindows51SbomRecord {
    param([string]$RepositoryRoot, [object]$Record, [object]$Bindings, [object]$Documents)
    if ($Record.schemaVersion -ne 1 -or $Record.status -cne 'verified-hosted-windows-package-inventory' -or
        $Record.openCvVersion -cne '5.1.0' -or $Record.packageVersion -cne '5.1.0' -or
        $Record.created -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$' -or
        @($Record.packages).Count -ne 8) { throw 'Hosted Windows SBOM evidence identity drifted.' }
    foreach ($name in @('published', 'signed', 'approved', 'finalReleaseSetComplete', 'activeIdentityPromoted', 'transitiveComponentInventoryComplete', 'vulnerabilityReviewComplete')) {
        if ($Record.limits.$name -isnot [bool] -or $Record.limits.$name) { throw "Hosted Windows SBOM cannot promote $name." }
    }
    $currentInputs = @(Get-HostedWindows51SbomInputs -RepositoryRoot $RepositoryRoot)
    # Original inventories retain the exact collector inputs from this immutable
    # baseline. New collections bind current inputs; neither rewrites old receipts.
    $historicalInputs = foreach ($inputFile in $currentInputs) {
        $lines = @(& git -C $RepositoryRoot show "2b6fe46d3a31f5aad172945508d22b24bce2c742:$($inputFile.path)")
        if ($LASTEXITCODE -ne 0) { throw 'Original hosted Windows SBOM collector input is missing.' }
        $bytes = [Text.Encoding]::UTF8.GetBytes((($lines -join "`n").TrimEnd()) + "`n")
        [ordered]@{ path = $inputFile.path; bytes = $bytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
    }
    $recordedInputs = $Record.generatorInputs | ConvertTo-Json -Depth 6 -Compress
    if (($Record.sources | ConvertTo-Json -Depth 6 -Compress) -cne ($Bindings.sources | ConvertTo-Json -Depth 6 -Compress) -or
        ($recordedInputs -cne ($currentInputs | ConvertTo-Json -Depth 6 -Compress) -and
         $recordedInputs -cne ($historicalInputs | ConvertTo-Json -Depth 6 -Compress))) { throw 'Hosted Windows SBOM source or generator binding drifted.' }
    for ($index = 0; $index -lt 8; $index++) {
        $package = $Record.packages[$index]
        $expected = $Bindings.packages[$index]
        foreach ($name in @('rid', 'role', 'sourceCommit', 'hostedRunId', 'packageId', 'fileName', 'artifactCopies', 'bytes', 'sha256')) {
            if (($package.$name | ConvertTo-Json -Compress) -cne ($expected.$name | ConvertTo-Json -Compress)) { throw "Hosted Windows SBOM package binding drifted: $name" }
        }
        $sbomPath = "packaging/release/opencv-5.1.0-hosted-windows-sbom/$($package.rid)/$($package.packageId).5.1.0.spdx.json"
        $actual = Get-HostedWindows51SbomFile -RepositoryRoot $RepositoryRoot -Path $sbomPath
        if ($package.sbom.path -cne $sbomPath -or $package.sbom.sha256 -cne $actual.sha256 -or
            $package.sbom.bytes -ne $actual.bytes -or -not $package.sbom.regenerationIdentical -or -not $package.sbom.checkPassed) { throw 'Hosted Windows SPDX document bytes or generation proof drifted.' }
        if ($package.entryCount -ne @($package.entries).Count -or $package.entryCount -lt 10) { throw 'Hosted Windows SPDX archive entry count drifted.' }
        $native = @($package.entries | Where-Object path -Like 'runtimes/*')
        if ($package.role -ceq 'managed') {
            $frameworks = @('net46', 'net461', 'net462', 'net47', 'net471', 'net472', 'net48', 'net481', 'netcoreapp3.1', 'net5.0', 'net6.0', 'net7.0', 'net8.0', 'net9.0', 'net10.0')
            $expectedLib = @($frameworks | ForEach-Object { "lib/$_/JYPPX.OpenCV.CSharp.API.dll"; "lib/$_/JYPPX.OpenCV.CSharp.API.xml" } | Sort-Object)
            if ($native.Count -ne 0 -or ((@($package.entries | Where-Object path -Like 'lib/*' | Select-Object -ExpandProperty path | Sort-Object)) -join '|') -cne ($expectedLib -join '|')) { throw 'Hosted managed SBOM must cover all 15 TFM DLL/XML pairs.' }
        } else {
            $expectedNative = @($expected.payload | ForEach-Object { "runtimes/$($package.rid)/native/$($_.path)|$($_.bytes)|$($_.sha256)" } | Sort-Object)
            $actualNative = @($native | ForEach-Object { "$($_.path)|$($_.bytes)|$($_.sha256)" } | Sort-Object)
            if (($actualNative -join "`n") -cne ($expectedNative -join "`n") -or
                @($package.entries | Where-Object path -Like 'licenses/*').Count -lt 3 -or
                @($package.entries | Where-Object path -CEQ 'build/JYPPX.OpenCV.runtime.provenance.json').Count -ne 1) { throw 'Hosted runtime SPDX payload/license/provenance closure drifted.' }
        }
        Assert-LocalPackageSbom51Document -Document $Documents[$sbomPath] -Package $package -SourceCommit $package.sourceCommit -Created $Record.created
    }
}
