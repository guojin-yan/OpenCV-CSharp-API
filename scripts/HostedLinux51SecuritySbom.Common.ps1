. (Join-Path $PSScriptRoot 'LocalPackageSbom51.Common.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-HostedLinux51SecuritySbomFile {
    param([string]$RepositoryRoot, [string]$Path, [switch]$Normalize)
    $absolute = Join-Path $RepositoryRoot $Path
    if ($Normalize) {
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes((([IO.File]::ReadAllText($absolute) -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd() + "`n")
    } else { $bytes = [IO.File]::ReadAllBytes($absolute) }
    return [ordered]@{ path = $Path; bytes = $bytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
}

function Assert-HostedLinux51SecuritySbomEqual {
    param([object]$Actual, [object]$Expected, [string]$Message)
    if (($Actual | ConvertTo-Json -Depth 35 -Compress) -cne ($Expected | ConvertTo-Json -Depth 35 -Compress)) { throw $Message }
}

function Get-HostedLinux51SecuritySbomInputs {
    param([string]$RepositoryRoot)
    foreach ($path in @('scripts/New-ReleasePackageSbom.ps1', 'scripts/PackageVersion.ps1',
        'scripts/ModernApi51Evidence.Common.ps1', 'scripts/LocalPackageSbom51.Common.ps1',
        'scripts/HostedLinux51SecuritySbom.Common.ps1', 'scripts/New-HostedLinux51SecurityPackageSbom.ps1',
        'scripts/Test-HostedLinux51SecurityPackageSbom.ps1', 'packaging/release/opencv-5.1.0-hosted-linux-security-sbom-evidence.schema.json')) {
        Get-HostedLinux51SecuritySbomFile -RepositoryRoot $RepositoryRoot -Path $path -Normalize
    }
}

function Get-HostedLinux51SecuritySbomBindings {
    param([string]$RepositoryRoot)
    $relative = 'packaging/release/opencv-5.1.0-hosted-linux-security-refresh-evidence.json'
    $source = ConvertFrom-LocalPackageSbom51Json -Json ([IO.File]::ReadAllText((Join-Path $RepositoryRoot $relative)))
    if ($source.status -cne 'verified-hosted-linux-x64-security-rebuild' -or $source.runId -ne 46653336105 -or
        $source.executedSourceCommit -cne '99be0301e0addaff5cc7e0997e5df2a40bed5645' -or
        $source.openCvVersion -cne '5.1.0' -or $source.packageVersion -cne '5.1.0' -or
        $source.coverage.runtimeNativeEntries -ne 71 -or $source.coverage.managedFrameworks -ne 15 -or
        $source.limits.publicationAllowed -or $source.limits.activeIdentityPromoted -or $source.limits.finalReleaseSbomApproved) {
        throw 'Successful Linux security rebuild evidence is required.'
    }
    $archiveFile = Get-HostedLinux51SecuritySbomFile -RepositoryRoot $RepositoryRoot -Path $source.evidenceArchive.path
    Assert-HostedLinux51SecuritySbomEqual $archiveFile $source.evidenceArchive 'Linux security evidence archive bytes drifted.'
    $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $RepositoryRoot $source.evidenceArchive.path))
    $metadata = @{}
    try {
        $entry = @($archive.Entries | Where-Object FullName -CEQ 'producer/producer.json')
        if ($entry.Count -ne 1) { throw 'Exactly one retained security producer is required.' }
        $stream = $entry[0].Open(); $memory = [IO.MemoryStream]::new()
        try { $stream.CopyTo($memory); $bytes = $memory.ToArray() } finally { $memory.Dispose(); $stream.Dispose() }
        foreach ($role in @('managed', 'full', 'mini')) {
            $specEntry = @($archive.Entries | Where-Object FullName -CEQ "package-metadata/$role.nuspec")
            if ($specEntry.Count -ne 1) { throw 'Retained original hosted nuspec is missing or ambiguous.' }
            $specStream = $specEntry[0].Open(); $specMemory = [IO.MemoryStream]::new()
            try { $specStream.CopyTo($specMemory); $specBytes = $specMemory.ToArray() } finally { $specMemory.Dispose(); $specStream.Dispose() }
            $metadata[$role] = [ordered]@{ bytes = $specBytes.Length; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($specBytes)).ToLowerInvariant() }
        }
    } finally { $archive.Dispose() }
    $retained = @($source.retainedFiles | Where-Object path -CEQ 'producer/producer.json')
    if ($retained.Count -ne 1 -or $retained[0].bytes -ne $bytes.Length -or
        $retained[0].sha256 -cne [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()) {
        throw 'Retained Linux security producer digest drifted.'
    }
    $producer = ConvertFrom-LocalPackageSbom51Json -Json ([Text.UTF8Encoding]::new($false, $true).GetString($bytes))
    if ($producer.status -cne 'verified-hosted-security-preview-only' -or $producer.sourceCommit -cne $source.executedSourceCommit -or
        $producer.runId -ne $source.runId -or $producer.openCvVersion -cne '5.1.0' -or $producer.packageVersion -cne '5.1.0' -or
        @($producer.packages).Count -ne 3 -or (@($producer.profiles.profile) -join '|') -cne 'full|mini') {
        throw 'Retained Linux security producer identity drifted.'
    }
    $artifact = @($source.artifacts | Where-Object name -CEQ 'linux-51-security-producer-x64')
    if ($artifact.Count -ne 1 -or $artifact[0].id -ne 15491134168 -or
        $artifact[0].archive.sha256 -cne 'a236641c3f088abed15fbf4ea25c9f9c77912db4ce67762364955bbdc3b59b22') {
        throw 'Original Linux security producer artifact drifted.'
    }
    $packages = foreach ($role in @('managed', 'full', 'mini')) {
        $package = @($producer.packages | Where-Object profile -CEQ $role)
        $id = if ($role -ceq 'managed') { 'JYPPX.OpenCV.CSharp.API' } else {
            'JYPPX.OpenCV.runtime.linux-x64.preview' + $(if ($role -ceq 'mini') { '.mini' } else { '' })
        }
        if ($package.Count -ne 1 -or $package[0].path -cne "packages/$id.5.1.0.nupkg") { throw 'Linux security package identity drifted.' }
        $row = [ordered]@{ rid = 'linux-x64'; role = $role; sourceCommit = $producer.sourceCommit; hostedRunId = $source.runId
            packageId = $id; fileName = "$id.5.1.0.nupkg"
            artifactCopies = @("$($source.artifactRoot)/artifacts/linux-51-security-producer-x64/$($package[0].path)")
            bytes = [long]$package[0].bytes; sha256 = $package[0].sha256; payload = @() }
        if ($role -cne 'managed') { $row.payload = @(@($producer.profiles | Where-Object profile -CEQ $role)[0].nativeFiles) }
        $row
    }
    return @{ sources = @((Get-HostedLinux51SecuritySbomFile $RepositoryRoot $relative -Normalize), $archiveFile)
        originalProducerArtifact = $artifact[0]; packages = @($packages); metadata = $metadata }
}

function Assert-HostedLinux51SecuritySbomRecord {
    param([string]$RepositoryRoot, [object]$Record, [object]$Bindings, [object]$Documents)
    if ($Record.schemaVersion -ne 1 -or $Record.status -cne 'verified-hosted-linux-security-package-inventory' -or
        $Record.openCvVersion -cne '5.1.0' -or $Record.packageVersion -cne '5.1.0' -or
        $Record.created -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$' -or @($Record.packages).Count -ne 3) {
        throw 'Linux security SBOM evidence identity drifted.'
    }
    foreach ($name in @('published', 'signed', 'approved', 'finalReleaseSetComplete', 'activeIdentityPromoted',
        'transitiveComponentInventoryComplete', 'vulnerabilityReviewComplete', 'allRidsRemediated')) {
        if ($Record.limits.$name -isnot [bool] -or $Record.limits.$name) { throw "Linux security SPDX inventory cannot promote $name." }
    }
    Assert-HostedLinux51SecuritySbomEqual $Record.sources $Bindings.sources 'Linux security SPDX source binding drifted.'
    Assert-HostedLinux51SecuritySbomEqual $Record.originalProducerArtifact $Bindings.originalProducerArtifact 'Linux security SPDX original artifact binding drifted.'
    Assert-HostedLinux51SecuritySbomEqual $Record.generatorInputs (@(Get-HostedLinux51SecuritySbomInputs $RepositoryRoot)) 'Linux security SPDX generator binding drifted.'
    for ($index = 0; $index -lt 3; $index++) {
        $package = $Record.packages[$index]; $expected = $Bindings.packages[$index]
        foreach ($name in @('rid', 'role', 'sourceCommit', 'hostedRunId', 'packageId', 'fileName', 'artifactCopies', 'bytes', 'sha256')) {
            Assert-HostedLinux51SecuritySbomEqual $package.$name $expected.$name "Linux security SPDX package binding drifted: $name"
        }
        $sbomPath = "packaging/release/opencv-5.1.0-hosted-linux-security-sbom/linux-x64/$($package.packageId).5.1.0.spdx.json"
        $actual = Get-HostedLinux51SecuritySbomFile $RepositoryRoot $sbomPath
        if ($package.sbom.path -cne $sbomPath -or $package.sbom.sha256 -cne $actual.sha256 -or $package.sbom.bytes -ne $actual.bytes -or
            -not $package.sbom.regenerationIdentical -or -not $package.sbom.checkPassed -or $package.entryCount -ne @($package.entries).Count) {
            throw 'Linux security SPDX document bytes or generation proof drifted.'
        }
        $native = @($package.entries | Where-Object path -Like 'runtimes/*')
        $nuspec = @($package.entries | Where-Object path -Like '*.nuspec')
        if ($nuspec.Count -ne 1 -or $nuspec[0].path -cne "$($package.packageId).nuspec" -or
            $nuspec[0].bytes -ne $Bindings.metadata[$package.role].bytes -or
            $nuspec[0].sha256 -cne $Bindings.metadata[$package.role].sha256) { throw 'SPDX nuspec differs from the actual source-bound hosted package metadata.' }
        if ($package.role -ceq 'managed') {
            $frameworks = @('net46', 'net461', 'net462', 'net47', 'net471', 'net472', 'net48', 'net481', 'netcoreapp3.1', 'net5.0', 'net6.0', 'net7.0', 'net8.0', 'net9.0', 'net10.0')
            $expectedLib = @($frameworks | ForEach-Object { "lib/$_/JYPPX.OpenCV.CSharp.API.dll"; "lib/$_/JYPPX.OpenCV.CSharp.API.xml" } | Sort-Object)
            Assert-HostedLinux51SecuritySbomEqual (@($package.entries | Where-Object path -Like 'lib/*' | Select-Object -ExpandProperty path | Sort-Object)) $expectedLib 'Linux managed SPDX must cover all 15 TFM DLL/XML pairs.'
            if ($native.Count -ne 0) { throw 'Linux managed SPDX cannot contain native assets.' }
        } else {
            $expectedNative = @($expected.payload | ForEach-Object { "runtimes/linux-x64/native/$($_.path)|$($_.bytes)|$($_.sha256)" } | Sort-Object)
            $actualNative = @($native | ForEach-Object { "$($_.path)|$($_.bytes)|$($_.sha256)" } | Sort-Object)
            Assert-HostedLinux51SecuritySbomEqual $actualNative $expectedNative 'Linux security SPDX native payload differs from the successful rebuild.'
            $licenses = @($package.entries | Where-Object path -Like 'licenses/*' | Select-Object -ExpandProperty path | Sort-Object)
            Assert-HostedLinux51SecuritySbomEqual $licenses @('licenses/LICENSE', 'licenses/opencv_contrib-LICENSE') 'Linux security SPDX packaged license inventory drifted.'
            if (@($package.entries | Where-Object path -CEQ 'build/JYPPX.OpenCV.runtime.provenance.json').Count -ne 1) { throw 'Linux security SPDX runtime provenance is missing.' }
            $modules = @($expected.payload | ForEach-Object { if ($_.path -cmatch '^libopencv_(.+)\.so\.5\.1\.0$') { $Matches[1] } } | Sort-Object)
            $comment = "Runtime RID/profile: linux-x64/$($package.role); strict source package version: 5.1.0.0; OpenCV modules: $($modules -join ','); synthetic inputs: false."
            if ($Documents[$sbomPath].packages[0].comment -cne $comment) { throw 'Linux security SPDX RID/profile/module provenance drifted.' }
        }
        Assert-LocalPackageSbom51Document -Document $Documents[$sbomPath] -Package $package -SourceCommit $package.sourceCommit -Created $Record.created
    }
}
