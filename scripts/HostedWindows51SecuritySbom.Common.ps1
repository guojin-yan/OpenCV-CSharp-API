. (Join-Path $PSScriptRoot 'LocalPackageSbom51.Common.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-HostedWindows51SecuritySbomFile {
    param([string]$RepositoryRoot, [string]$Path, [switch]$Normalize)
    $absolute = Join-Path $RepositoryRoot $Path
    $bytes = if ($Normalize) {
        [Text.UTF8Encoding]::new($false).GetBytes((([IO.File]::ReadAllText($absolute) -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n")
    } else { [IO.File]::ReadAllBytes($absolute) }
    return [ordered]@{ path = $Path; bytes = $bytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
}

function Get-HostedWindows51SecuritySbomInputs {
    param([string]$RepositoryRoot)
    foreach ($path in @('scripts/New-ReleasePackageSbom.ps1', 'scripts/PackageVersion.ps1',
        'scripts/ModernApi51Evidence.Common.ps1', 'scripts/LocalPackageSbom51.Common.ps1',
        'scripts/HostedWindows51SecuritySbom.Common.ps1', 'scripts/New-HostedWindows51SecurityPackageSbom.ps1',
        'scripts/Test-HostedWindows51SecurityPackageSbom.ps1', 'packaging/release/opencv-5.1.0-hosted-windows-security-sbom-evidence.schema.json')) {
        Get-HostedWindows51SecuritySbomFile -RepositoryRoot $RepositoryRoot -Path $path -Normalize
    }
}

function Get-HostedWindows51SecuritySbomBindings {
    param([string]$RepositoryRoot)
    $sources = [Collections.Generic.List[object]]::new()
    $packages = [Collections.Generic.List[object]]::new()
    $artifacts = [Collections.Generic.List[object]]::new()
    $expectedMetadata = @{
        'win-arm64/full' = @{ bytes = 954; sha256 = '086f87faa44f1d699aeaeb903ce85a394d11802be7e6c893d2146fb271edcee8' }
        'win-arm64/managed' = @{ bytes = 1640; sha256 = 'a7d458a6a8292500acc71dc203c62a14e65e4edfa0a4fe72f6854d374927d451' }
        'win-arm64/mini' = @{ bytes = 959; sha256 = '3cfbd07e724c771e46dc629b6d1445e78f16d9c96f0ce08f12181d4b69834cd3' }
        'win-x64/full' = @{ bytes = 948; sha256 = 'a074f5e58011abb9faafdc96999ae909e26e7552045d27814923e6ce4924bb3f' }
        'win-x64/managed' = @{ bytes = 1640; sha256 = '7477ea0e7aea7ec94867f964baa4bfde71e11cb0f4aebc73c6b219bed447de6e' }
        'win-x64/mini' = @{ bytes = 953; sha256 = '7f4503e30c4abbcfcc9dab0ff79977915a46c33838c391965a2862493ba9b79a' }
        'win-x86/full' = @{ bytes = 948; sha256 = '75b4e892008a0c81569db4d0dc6f4ce108a6019c46963d8d2f383b7b91e41190' }
        'win-x86/managed' = @{ bytes = 1640; sha256 = 'a7d458a6a8292500acc71dc203c62a14e65e4edfa0a4fe72f6854d374927d451' }
    }
    foreach ($configuration in @(
        @{ Path = 'packaging/release/opencv-5.1.0-hosted-protobuf-evidence.json'; Run = 46587509889; Commit = '6bf8831720eb4839b47aeccb059e1fd8fd45a461'; Status = 'verified-hosted-windows-x64-security-rebuild'; Rids = @('win-x64') },
        @{ Path = 'packaging/release/opencv-5.1.0-windows-security-evidence.json'; Run = 46603369647; Commit = '3c559bf6ff20caec301545167e65c03d13079d1f'; Status = 'verified-hosted-windows-arm64-x86-security-rebuild'; Rids = @('win-arm64', 'win-x86') }
    )) {
        $source = ConvertFrom-LocalPackageSbom51Json -Json ([IO.File]::ReadAllText((Join-Path $RepositoryRoot $configuration.Path)))
        if ($source.status -cne $configuration.Status -or $source.runId -ne $configuration.Run -or
            $source.executedSourceCommit -cne $configuration.Commit -or $source.openCvVersion -cne '5.1.0' -or
            $source.packageVersion -cne '5.1.0' -or $source.limits.publicationAllowed -or
            $source.limits.activeIdentityPromoted -or $source.limits.finalReleaseSbomApproved -or $source.limits.allRidsRemediated) {
            throw 'Successful Windows security rebuild identity is required.'
        }
        $sources.Add((Get-HostedWindows51SecuritySbomFile $RepositoryRoot $configuration.Path -Normalize))
        $archiveFile = Get-HostedWindows51SecuritySbomFile $RepositoryRoot $source.evidenceArchive.path
        if (($archiveFile | ConvertTo-Json -Compress) -cne ($source.evidenceArchive | ConvertTo-Json -Compress)) { throw 'Windows security retained evidence archive differs.' }
        $sources.Add($archiveFile)
        $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $RepositoryRoot $source.evidenceArchive.path))
        try {
            foreach ($rid in $configuration.Rids) {
                $managed = $null
                $profiles = if ($rid -ceq 'win-x86') { @('full') } else { @('full', 'mini') }
                foreach ($profile in $profiles) {
                    $retainedPath = if ($rid -ceq 'win-x64') { "$profile/producer/producer.json" } else { "$rid/$profile/producer/producer.json" }
                    $entry = @($archive.Entries | Where-Object FullName -CEQ $retainedPath)
                    $bound = @($source.retainedFiles | Where-Object path -CEQ $retainedPath)
                    if ($entry.Count -ne 1 -or $bound.Count -ne 1) { throw 'Exactly one retained security producer is required.' }
                    $stream = $entry[0].Open(); $memory = [IO.MemoryStream]::new()
                    try { $stream.CopyTo($memory); $bytes = $memory.ToArray() } finally { $memory.Dispose(); $stream.Dispose() }
                    if ($bound[0].bytes -ne $bytes.Length -or $bound[0].sha256 -cne [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()) { throw 'Retained Windows security producer bytes differ.' }
                    $producer = ConvertFrom-LocalPackageSbom51Json -Json ([Text.UTF8Encoding]::new($false, $true).GetString($bytes))
                    $expectedNativeCount = if ($profile -ceq 'full') { 18 } else { 7 }
                    if ($producer.status -cne 'verified-hosted-preview-only' -or $producer.rid -cne $rid -or
                        $producer.profile -cne $profile -or $producer.sourceCommit -cne $configuration.Commit -or
                        $producer.runId -ne $configuration.Run -or $producer.ctestPassed -ne 3 -or
                        $producer.publicationAllowed -or $producer.activeIdentityPromoted -or
                        $producer.upstream.opencvCommit -cne 'e4f78fbcf1a773fbed69e14500e8b734963eb585' -or
                        $producer.upstream.contribCommit -cne 'b67a855188a3d683813731010f6d39ac614733a4' -or
                        @($producer.packages).Count -ne 2 -or @($producer.nativeFiles).Count -ne $expectedNativeCount) { throw 'Retained Windows security producer identity differs.' }
                    $artifactName = if ($rid -ceq 'win-x64') { "windows-x64-51-input-producer-$profile" } else { "windows-51-security-producer-$rid-$profile" }
                    $artifact = @($source.artifacts | Where-Object name -CEQ $artifactName)
                    if ($artifact.Count -ne 1) { throw 'Original security producer artifact is missing.' }
                    $artifacts.Add($artifact[0])
                    foreach ($package in $producer.packages) {
                        $name = [string]$package.path
                        $role = if ($name -ceq 'JYPPX.OpenCV.CSharp.API.5.1.0.nupkg') { 'managed' } else { $profile }
                        $id = if ($role -ceq 'managed') { 'JYPPX.OpenCV.CSharp.API' } else { "JYPPX.OpenCV.runtime.$rid" + $(if ($role -ceq 'mini') { '.mini' } else { '' }) }
                        if ($name -cne "$id.5.1.0.nupkg") { throw 'Original security package identity differs.' }
                        $copy = "$($source.artifactRoot)/artifacts/$artifactName/packages/$name"
                        if ($role -ceq 'managed' -and $null -ne $managed) {
                            if ($managed.sha256 -cne $package.sha256 -or $managed.bytes -ne $package.bytes) { throw 'Same-run managed copies differ.' }
                            $managed.artifactCopies += $copy
                            continue
                        }
                        $row = [ordered]@{ rid = $rid; role = $role; sourceCommit = $source.executedSourceCommit; hostedRunId = $source.runId
                            packageId = $id; fileName = $name; artifactCopies = @($copy); bytes = [long]$package.bytes; sha256 = $package.sha256
                            payload = @(); modules = @(); metadata = $expectedMetadata["$rid/$role"] }
                        if ($role -cne 'managed') { $row.payload = @($producer.nativeFiles); $row.modules = @($producer.modules) }
                        $packages.Add($row)
                        if ($role -ceq 'managed') { $managed = $row }
                    }
                }
            }
        } finally { $archive.Dispose() }
    }
    return @{ sources = @($sources); packages = @($packages); originalProducerArtifacts = @($artifacts) }
}

function Assert-HostedWindows51SecuritySbomRecord {
    param([string]$RepositoryRoot, [object]$Record, [object]$Bindings, [object]$Documents)
    if ($Record.schemaVersion -ne 1 -or $Record.status -cne 'verified-hosted-windows-security-package-inventory' -or
        $Record.openCvVersion -cne '5.1.0' -or $Record.packageVersion -cne '5.1.0' -or
        $Record.created -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$' -or
        @($Record.packages).Count -ne 8) { throw 'Hosted Windows SBOM evidence identity drifted.' }
    foreach ($name in @('published', 'signed', 'approved', 'finalReleaseSetComplete', 'activeIdentityPromoted', 'transitiveComponentInventoryComplete', 'vulnerabilityReviewComplete', 'allRidsRemediated')) {
        if ($Record.limits.$name -isnot [bool] -or $Record.limits.$name) { throw "Hosted Windows SBOM cannot promote $name." }
    }
    $currentInputs = @(Get-HostedWindows51SecuritySbomInputs -RepositoryRoot $RepositoryRoot)
    if (($Record.sources | ConvertTo-Json -Depth 6 -Compress) -cne ($Bindings.sources | ConvertTo-Json -Depth 6 -Compress) -or
        ($Record.originalProducerArtifacts | ConvertTo-Json -Depth 6 -Compress) -cne ($Bindings.originalProducerArtifacts | ConvertTo-Json -Depth 6 -Compress) -or
        ($Record.generatorInputs | ConvertTo-Json -Depth 6 -Compress) -cne ($currentInputs | ConvertTo-Json -Depth 6 -Compress)) { throw 'Windows security SPDX source, original artifact or generator binding differs.' }
    for ($index = 0; $index -lt 8; $index++) {
        $package = $Record.packages[$index]
        $expected = $Bindings.packages[$index]
        foreach ($name in @('rid', 'role', 'sourceCommit', 'hostedRunId', 'packageId', 'fileName', 'artifactCopies', 'bytes', 'sha256')) {
            if (($package.$name | ConvertTo-Json -Compress) -cne ($expected.$name | ConvertTo-Json -Compress)) { throw "Hosted Windows SBOM package binding drifted: $name" }
        }
        $sbomPath = "packaging/release/opencv-5.1.0-hosted-windows-security-sbom/$($package.rid)/$($package.packageId).5.1.0.spdx.json"
        $actual = Get-HostedWindows51SecuritySbomFile -RepositoryRoot $RepositoryRoot -Path $sbomPath
        if ($package.sbom.path -cne $sbomPath -or $package.sbom.sha256 -cne $actual.sha256 -or
            $package.sbom.bytes -ne $actual.bytes -or -not $package.sbom.regenerationIdentical -or -not $package.sbom.checkPassed) { throw 'Hosted Windows SPDX document bytes or generation proof drifted.' }
        if ($package.entryCount -ne @($package.entries).Count -or $package.entryCount -lt 10) { throw 'Hosted Windows SPDX archive entry count drifted.' }
        $native = @($package.entries | Where-Object path -Like 'runtimes/*')
        # These metadata digests were measured from the exact original unsigned
        # archives above; -RequirePackageArtifacts independently rechecks them.
        $nuspec = @($package.entries | Where-Object path -Like '*.nuspec')
        if ($nuspec.Count -ne 1 -or $nuspec[0].path -cne "$($package.packageId).nuspec" -or
            $nuspec[0].bytes -ne $expected.metadata.bytes -or $nuspec[0].sha256 -cne $expected.metadata.sha256) { throw 'Windows security SPDX nuspec differs from original metadata.' }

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
        if ($package.role -cne 'managed') {
            $modules = @($expected.modules | Sort-Object)
            $comment = "Runtime RID/profile: $($package.rid)/$($package.role); strict source package version: 5.1.0.0; OpenCV modules: $($modules -join ','); synthetic inputs: false."
            if ($Documents[$sbomPath].packages[0].comment -cne $comment) { throw 'Windows security SPDX RID/profile/module provenance differs.' }
        }
        Assert-LocalPackageSbom51Document -Document $Documents[$sbomPath] -Package $package -SourceCommit $package.sourceCommit -Created $Record.created
    }
}
