param(
    [string]$Rid = "ubuntu.24.04-x64",
    [string]$RuntimeProfile = "full",
    [string]$OpenCvVersion = "5.1.0",
    [string]$NativeRuntimeDir,
    [string]$OpenCvRuntimeDir,
    [string]$OpenCvSourceDir,
    [string]$OpenCvContribSourceDir = "",
    [string]$OpenCvInstallDir = "",
    [string]$HostedRunner = "",
    [string]$RunnerImage = "",
    [string]$RunnerImageVersion = "",
    [string]$HostedDistro = "",
    [string]$HostedDistroVersion = "",
    [string]$HostedArchitecture = "",
    [string]$HostedPackageArchitecture = "",
    [string]$HostedLibc = "",
    [string]$HostedCpuModel = "",
    [string]$HostedMemoryBytes = "",
    [string]$HostedDiskAvailableBytes = "",
    [string]$HostedOsCaption = "",
    [string]$HostedOsVersion = "",
    [string]$HostedOsBuildNumber = "",
    [string]$HostedProcessArchitecture = "",
    [string]$VisualStudioVersion = "",
    [string]$MsvcVersion = "",
    [string]$WindowsSdkVersion = "",
    [string]$CMakeVersion = "",
    [string]$CMakeGenerator = "",
    [string]$CMakePlatform = "",
    [string]$BuildConfiguration = "",
    [string]$CompilerPath = "",
    [string]$LinkerPath = "",
    [string]$LibrarianPath = "",
    [string]$DumpbinPath = "",
    [string]$CompilerVersion = "",
    [string]$AssemblerVersion = "",
    [string]$NinjaVersion = "",
    [string]$DotNetVersion = "",
    [string]$OpenCvCMakeArguments = "",
    [string]$PeAuditEvidence = "",
    [string]$WindowsTargetExecutionEvidence = "",
    [string]$ElfAuditEvidence = "",
    [string]$OpenCvCpuConfiguration = "",
    [string]$ExcludedForeignToolDirectories = "",
    [string]$OpenCvAsmConfiguration = "",
    [string]$NativeWrapperSources = "",
    [string]$NativeWrapperSourceCount = "",
    [string]$NativeAbiFunctionCount = "",
    [string]$ContainerImage = "",
    [string]$ContainerImageId = "",
    [string]$ContainerImageDigest = "",
    [string]$ContainerDistro = "",
    [string]$ContainerDistroVersion = "",
    [string]$ContainerArchitecture = "",
    [string]$ContainerPackageArchitecture = "",
    [string]$ContainerLibc = "",
    [string]$PowerShellVersion = "",
    [string]$PowerShellArchiveSha256 = "",
    [string]$OpenCvExtraCMakeArgs = "",
    [string]$OpenCvSourcePatchEvidence = "",
    [switch]$GenericLinuxPreview,
    [string]$OutputRoot = "artifacts/runtime-inputs",
    [string]$RuntimePackageMatrix = "packaging/runtime/runtime-package-matrix.json"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path

if ($GenericLinuxPreview -and ($Rid -notin @("ubuntu.22.04-x64", "ubuntu.22.04-arm64") -or $RuntimeProfile -notin @("full", "mini"))) {
    throw "Generic Linux preview runtime-input artifacts require Ubuntu 22.04 x64 or ARM64 Full or Mini. Actual: $Rid/$RuntimeProfile"
}

function Resolve-InputDirectory {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        throw "$Name is required to create a runtime-input artifact."
    }

    $candidate = if ([System.IO.Path]::IsPathRooted($Value)) {
        $Value
    }
    else {
        Join-Path $repoRoot $Value
    }

    if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
        throw "$Name directory was not found: $candidate"
    }

    return (Resolve-Path -LiteralPath $candidate).Path
}

function Get-RuntimeMatrix {
    param([Parameter(Mandatory = $true)][string]$MatrixPath)

    $matrixCandidate = if ([System.IO.Path]::IsPathRooted($MatrixPath)) {
        $MatrixPath
    }
    else {
        Join-Path $repoRoot $MatrixPath
    }

    if (-not (Test-Path -LiteralPath $matrixCandidate -PathType Leaf)) {
        throw "Runtime package matrix was not found: $matrixCandidate"
    }

    return Get-Content -LiteralPath $matrixCandidate -Raw | ConvertFrom-Json
}

function Get-OptionalStringProperty {
    param(
        [Parameter(Mandatory = $true)]
        [object]$InputObject,
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) {
        return ""
    }

    return [string]$property.Value
}

function Test-WindowsRid {
    param([Parameter(Mandatory = $true)][string]$RuntimeIdentifier)
    return $RuntimeIdentifier.StartsWith("win-", [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-ElfBinary {
    param([Parameter(Mandatory = $true)][string]$Path)

    $stream = [System.IO.File]::OpenRead($Path)
    try {
        if ($stream.Length -lt 4) {
            return $false
        }

        $magic = [byte[]]::new(4)
        $bytesRead = $stream.Read($magic, 0, $magic.Length)
        return $bytesRead -eq 4 -and
            $magic[0] -eq 0x7f -and
            $magic[1] -eq 0x45 -and
            $magic[2] -eq 0x4c -and
            $magic[3] -eq 0x46
    }
    finally {
        $stream.Dispose()
    }
}

function Assert-NoAbsoluteElfRuntimePaths {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PlatformFamily,
        [Parameter(Mandatory = $true)]
        [string[]]$Directories
    )

    if (-not $PlatformFamily.Equals("linux", [System.StringComparison]::OrdinalIgnoreCase)) {
        return
    }

    $elfFiles = @(
        $Directories |
            ForEach-Object { Get-ChildItem -LiteralPath $_ -File -ErrorAction SilentlyContinue } |
            Where-Object { Test-ElfBinary -Path $_.FullName }
    )
    if ($elfFiles.Count -eq 0) {
        return
    }

    $readElf = @(Get-Command -Name "readelf" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($readElf.Count -eq 0) {
        throw "readelf is required to audit real Linux runtime-input ELF dynamic paths."
    }

    foreach ($file in $elfFiles) {
        $dynamicSection = @(& $readElf[0].Source -d -- $file.FullName 2>&1)
        if ($LASTEXITCODE -ne 0) {
            throw "readelf failed while auditing runtime-input ELF file: $($file.FullName)"
        }

        foreach ($line in $dynamicSection) {
            $match = [regex]::Match([string]$line, '\((?:RPATH|RUNPATH)\).*\[(?<paths>[^\]]*)\]')
            if (-not $match.Success) {
                continue
            }

            foreach ($dynamicPath in @($match.Groups["paths"].Value.Split(":", [System.StringSplitOptions]::RemoveEmptyEntries))) {
                $candidate = $dynamicPath.Trim()
                if ($candidate.StartsWith("/", [System.StringComparison]::Ordinal) -or $candidate -match '^[A-Za-z]:[\\/]') {
                    throw "ELF runtime contains an absolute RPATH/RUNPATH entry: $($file.Name) -> $candidate"
                }
            }
        }
    }
}

function Get-NativeLoaderFileNames {
    param([Parameter(Mandatory = $true)][string]$RuntimeIdentifier)

    if (Test-WindowsRid -RuntimeIdentifier $RuntimeIdentifier) {
        return @("JYPPX.OpenCV.Native.dll")
    }

    return @("libJYPPX.OpenCV.Native.so")
}

function Resolve-OpenCvModuleRuntimeFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RuntimeDirectory,
        [Parameter(Mandatory = $true)]
        [string]$Module,
        [Parameter(Mandatory = $true)]
        [string]$RuntimeIdentifier,
        [Parameter(Mandatory = $true)]
        [string]$BinarySuffix,
        [Parameter(Mandatory = $true)]
        [string]$Version
    )

    if (Test-WindowsRid -RuntimeIdentifier $RuntimeIdentifier) {
        return Join-Path $RuntimeDirectory "opencv_$Module$BinarySuffix.dll"
    }

    $candidates = @(
        (Join-Path $RuntimeDirectory "libopencv_$Module.so"),
        (Join-Path $RuntimeDirectory "libopencv_$Module.so.$Version")
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }

    $globbed = @(Get-ChildItem -LiteralPath $RuntimeDirectory -Filter "libopencv_$Module.so*" -File -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 1)
    if ($globbed.Count -gt 0) {
        return $globbed[0].FullName
    }

    return $candidates[1]
}

function Copy-RequiredFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Source,
        [Parameter(Mandatory = $true)]
        [string]$DestinationDirectory,
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]]$Entries
    )

    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) {
        throw "Runtime input file was not found: $Source"
    }

    New-Item -ItemType Directory -Force -Path $DestinationDirectory | Out-Null
    $destination = Join-Path $DestinationDirectory (Split-Path -Leaf $Source)
    Copy-Item -LiteralPath $Source -Destination $destination -Force
    $Entries.Add([pscustomobject]@{
        FileName = Split-Path -Leaf $Source
        SourcePath = [System.IO.Path]::GetFullPath($Source)
        ArtifactPath = ([System.IO.Path]::GetRelativePath($artifactRootFullPath, $destination) -replace "\\", "/")
    })
}

$matrix = Get-RuntimeMatrix -MatrixPath $RuntimePackageMatrix
$ridSpec = @($matrix.rids | Where-Object { $_.rid -eq $Rid } | Select-Object -First 1)
if ($ridSpec.Count -eq 0) {
    throw "RID '$Rid' was not found in runtime package matrix."
}

$profileSpec = @($matrix.profiles | Where-Object { $_.name -eq $RuntimeProfile } | Select-Object -First 1)
if ($profileSpec.Count -eq 0) {
    throw "Runtime profile '$RuntimeProfile' was not found in runtime package matrix."
}

$ridDefinition = $ridSpec[0]
$profileDefinition = $profileSpec[0]
$nativeRuntimePath = Resolve-InputDirectory -Name "NativeRuntimeDir" -Value $NativeRuntimeDir
$openCvRuntimePath = Resolve-InputDirectory -Name "OpenCvRuntimeDir" -Value $OpenCvRuntimeDir
$openCvSourcePath = Resolve-InputDirectory -Name "OpenCvSourceDir" -Value $OpenCvSourceDir
$requiresContribSource = @($profileDefinition.modules) -contains "ml"
if ($requiresContribSource -and [string]::IsNullOrWhiteSpace($OpenCvContribSourceDir)) {
    throw "OpenCvContribSourceDir is required because runtime profile '$RuntimeProfile' requires the OpenCV 5 ml module."
}
$openCvContribSourcePath = if ([string]::IsNullOrWhiteSpace($OpenCvContribSourceDir)) { "" } else { Resolve-InputDirectory -Name "OpenCvContribSourceDir" -Value $OpenCvContribSourceDir }
$openCvInstallPath = if ([string]::IsNullOrWhiteSpace($OpenCvInstallDir)) { "" } else { Resolve-InputDirectory -Name "OpenCvInstallDir" -Value $OpenCvInstallDir }

$auditedSourcePatches = [System.Collections.Generic.List[object]]::new()
if ($OpenCvVersion -in @("5.0.0", "5.1.0")) {
    $patchRelativePath = "packaging/runtime/patches/opencv-$OpenCvVersion-photo-ccm-instance-color-space.patch"
    $patchPath = Join-Path $repoRoot $patchRelativePath
    $targetRelativePath = "modules/photo/src/ccm/ccm.cpp"
    $targetPath = Join-Path $openCvSourcePath $targetRelativePath
    if (-not (Test-Path -LiteralPath $patchPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $targetPath -PathType Leaf)) {
        throw "Audited OpenCV photo CCM source patch evidence was not found."
    }

    $targetText = [System.IO.File]::ReadAllText($targetPath)
    if ($targetText.Contains("    RGBBase_& cs;", [System.StringComparison]::Ordinal) -or
        -not $targetText.Contains("    RGBBase_ cs;", [System.StringComparison]::Ordinal)) {
        throw "OpenCV photo CCM per-instance color-space patch was not applied to the runtime source."
    }

    $auditedSourcePatches.Add([ordered]@{
        Path = $patchRelativePath
        Sha256 = (Get-FileHash -LiteralPath $patchPath -Algorithm SHA256).Hash
        Target = $targetRelativePath
        Reason = "keep ColorCorrectionModel color-space state per instance"
    })
}

$protobufSourcePatch = if ($OpenCvVersion -eq '5.1.0') {
    # Validate before creating/removing artifact directories. This records source
    # state; it does not by itself prove an existing binary was rebuilt from it.
    & (Join-Path $PSScriptRoot 'Apply-Protobuf51SecurityPatch.ps1') `
        -OpenCvSourceDir $openCvSourcePath -OpenCvVersion $OpenCvVersion -CheckOnly | ConvertFrom-Json
}
else { $null }
if ($null -ne $protobufSourcePatch) { $auditedSourcePatches.Add($protobufSourcePatch) }
$libPngSourcePatch = if ($OpenCvVersion -eq '5.1.0') {
    & (Join-Path $PSScriptRoot 'Apply-LibPng51StreamPatch.ps1') `
        -OpenCvSourceDir $openCvSourcePath -OpenCvVersion $OpenCvVersion -CheckOnly | ConvertFrom-Json
}
else { $null }
if ($null -ne $libPngSourcePatch) { $auditedSourcePatches.Add($libPngSourcePatch) }

$outputRootCandidate = if ([System.IO.Path]::IsPathRooted($OutputRoot)) {
    $OutputRoot
}
else {
    Join-Path $repoRoot $OutputRoot
}

$artifactRootFullPath = [System.IO.Path]::GetFullPath((Join-Path $outputRootCandidate "$Rid-$RuntimeProfile"))
$nativeArtifactDir = Join-Path $artifactRootFullPath "native-wrapper"
$openCvRuntimeArtifactDir = Join-Path $artifactRootFullPath "opencv-runtime"
$openCvSourceArtifactDir = Join-Path $artifactRootFullPath "opencv-source"
$openCvInstallArtifactDir = Join-Path $artifactRootFullPath "opencv-install"

if (Test-Path -LiteralPath $artifactRootFullPath -PathType Container) {
    Remove-Item -LiteralPath $artifactRootFullPath -Recurse -Force
}

New-Item -ItemType Directory -Force -Path $nativeArtifactDir, $openCvRuntimeArtifactDir, $openCvSourceArtifactDir | Out-Null

$runtimeEntries = [System.Collections.Generic.List[object]]::new()
$nativeEntries = [System.Collections.Generic.List[object]]::new()
$licenseEntries = [System.Collections.Generic.List[object]]::new()

foreach ($loader in (Get-NativeLoaderFileNames -RuntimeIdentifier $Rid)) {
    Copy-RequiredFile -Source (Join-Path $nativeRuntimePath $loader) -DestinationDirectory $nativeArtifactDir -Entries $nativeEntries
}

$openCvBinarySuffix = (($OpenCvVersion -split "\.") | Select-Object -First 3) -join ""
foreach ($module in @($profileSpec.modules)) {
    if ([string]::IsNullOrWhiteSpace([string]$module)) {
        continue
    }

    $moduleFile = Resolve-OpenCvModuleRuntimeFile `
        -RuntimeDirectory $openCvRuntimePath `
        -Module ([string]$module) `
        -RuntimeIdentifier $Rid `
        -BinarySuffix $openCvBinarySuffix `
        -Version $OpenCvVersion
    Copy-RequiredFile -Source $moduleFile -DestinationDirectory $openCvRuntimeArtifactDir -Entries $runtimeEntries
}

$runtimeCopyPatterns = if (Test-WindowsRid -RuntimeIdentifier $Rid) {
    @("opencv*.dll")
}
else {
    @("libopencv_*.so*")
}

foreach ($pattern in $runtimeCopyPatterns) {
    foreach ($file in @(Get-ChildItem -LiteralPath $openCvRuntimePath -Filter $pattern -File -ErrorAction SilentlyContinue)) {
        $destination = Join-Path $openCvRuntimeArtifactDir $file.Name
        if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) {
            Copy-Item -LiteralPath $file.FullName -Destination $destination -Force
            $runtimeEntries.Add([pscustomobject]@{
                FileName = $file.Name
                SourcePath = $file.FullName
                ArtifactPath = ([System.IO.Path]::GetRelativePath($artifactRootFullPath, $destination) -replace "\\", "/")
            })
        }
    }
}

Assert-NoAbsoluteElfRuntimePaths `
    -PlatformFamily (Get-OptionalStringProperty -InputObject $ridDefinition -Name "platformFamily") `
    -Directories @($nativeArtifactDir, $openCvRuntimeArtifactDir)

$openCvLicense = Join-Path $openCvSourcePath "LICENSE"
if (-not (Test-Path -LiteralPath $openCvLicense -PathType Leaf)) {
    throw "OpenCV source LICENSE was not found: $openCvLicense"
}

Copy-Item -LiteralPath $openCvLicense -Destination (Join-Path $openCvSourceArtifactDir "LICENSE") -Force
$licenseEntries.Add([pscustomobject]@{
    FileName = "LICENSE"
    SourcePath = [System.IO.Path]::GetFullPath($openCvLicense)
    ArtifactPath = "opencv-source/LICENSE"
})

if (-not [string]::IsNullOrWhiteSpace($openCvContribSourcePath)) {
    $openCvContribLicense = Join-Path $openCvContribSourcePath "LICENSE"
    if (-not (Test-Path -LiteralPath $openCvContribLicense -PathType Leaf)) {
        throw "OpenCV contrib source LICENSE was not found: $openCvContribLicense"
    }

    Copy-Item -LiteralPath $openCvContribLicense -Destination (Join-Path $openCvSourceArtifactDir "opencv_contrib-LICENSE") -Force
    $licenseEntries.Add([pscustomobject]@{
        FileName = "opencv_contrib-LICENSE"
        SourcePath = [System.IO.Path]::GetFullPath($openCvContribLicense)
        ArtifactPath = "opencv-source/opencv_contrib-LICENSE"
    })
}

$ippicvReadme = Join-Path (Join-Path (Join-Path $openCvSourcePath "3rdparty") "ippicv") "readme.htm"
if (Test-Path -LiteralPath $ippicvReadme -PathType Leaf) {
    $ippicvArtifactDir = Join-Path (Join-Path $openCvSourceArtifactDir "3rdparty") "ippicv"
    New-Item -ItemType Directory -Force -Path $ippicvArtifactDir | Out-Null
    Copy-Item -LiteralPath $ippicvReadme -Destination (Join-Path $ippicvArtifactDir "readme.htm") -Force
    $licenseEntries.Add([pscustomobject]@{
        FileName = "readme.htm"
        SourcePath = [System.IO.Path]::GetFullPath($ippicvReadme)
        ArtifactPath = "opencv-source/3rdparty/ippicv/readme.htm"
    })
}

if (-not [string]::IsNullOrWhiteSpace($openCvInstallPath)) {
    $installLicenseDir = @(
        (Join-Path $openCvInstallPath "etc/licenses"),
        (Join-Path $openCvInstallPath "sdk/etc/licenses")
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Container } | Select-Object -First 1
    if (-not [string]::IsNullOrWhiteSpace($installLicenseDir)) {
        $installArtifactLicenseDir = Join-Path $openCvInstallArtifactDir "etc/licenses"
        New-Item -ItemType Directory -Force -Path $installArtifactLicenseDir | Out-Null
        foreach ($file in @(Get-ChildItem -LiteralPath $installLicenseDir -File -ErrorAction SilentlyContinue)) {
            Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $installArtifactLicenseDir $file.Name) -Force
            $licenseEntries.Add([pscustomobject]@{
                FileName = $file.Name
                SourcePath = $file.FullName
                ArtifactPath = "opencv-install/etc/licenses/$($file.Name)"
            })
        }
    }
}

$manifest = [ordered]@{
    SchemaVersion = 1
    Rid = $Rid
    OpenCvRid = [string]$ridDefinition.opencvRid
    PlatformFamily = Get-OptionalStringProperty -InputObject $ridDefinition -Name "platformFamily"
    Distro = Get-OptionalStringProperty -InputObject $ridDefinition -Name "distro"
    DistroVersion = Get-OptionalStringProperty -InputObject $ridDefinition -Name "distroVersion"
    MatrixRunner = Get-OptionalStringProperty -InputObject $ridDefinition -Name "runner"
    HostedRunner = $HostedRunner
    RunnerImage = $RunnerImage
    RunnerImageVersion = $RunnerImageVersion
    HostedDistro = $HostedDistro
    HostedDistroVersion = $HostedDistroVersion
    HostedArchitecture = $HostedArchitecture
    HostedPackageArchitecture = $HostedPackageArchitecture
    HostedLibc = $HostedLibc
    HostedCpuModel = $HostedCpuModel
    HostedMemoryBytes = $HostedMemoryBytes
    HostedDiskAvailableBytes = $HostedDiskAvailableBytes
    HostedOsCaption = $HostedOsCaption
    HostedOsVersion = $HostedOsVersion
    HostedOsBuildNumber = $HostedOsBuildNumber
    HostedProcessArchitecture = $HostedProcessArchitecture
    VisualStudioVersion = $VisualStudioVersion
    MsvcVersion = $MsvcVersion
    WindowsSdkVersion = $WindowsSdkVersion
    CMakeVersion = $CMakeVersion
    CMakeGenerator = $CMakeGenerator
    CMakePlatform = $CMakePlatform
    BuildConfiguration = $BuildConfiguration
    CompilerPath = $CompilerPath
    LinkerPath = $LinkerPath
    LibrarianPath = $LibrarianPath
    DumpbinPath = $DumpbinPath
    CompilerVersion = $CompilerVersion
    AssemblerVersion = $AssemblerVersion
    NinjaVersion = $NinjaVersion
    DotNetVersion = $DotNetVersion
    OpenCvCMakeArguments = $OpenCvCMakeArguments
    PeAuditEvidence = $PeAuditEvidence
    WindowsTargetExecutionEvidence = $WindowsTargetExecutionEvidence
    ElfAuditEvidence = $ElfAuditEvidence
    OpenCvCpuConfiguration = $OpenCvCpuConfiguration
    ExcludedForeignToolDirectories = $ExcludedForeignToolDirectories
    OpenCvAsmConfiguration = $OpenCvAsmConfiguration
    NativeWrapperSources = $NativeWrapperSources
    NativeWrapperSourceCount = $NativeWrapperSourceCount
    NativeAbiFunctionCount = $NativeAbiFunctionCount
    ContainerImage = $ContainerImage
    ContainerImageId = $ContainerImageId
    ContainerImageDigest = $ContainerImageDigest
    ContainerDistro = $ContainerDistro
    ContainerDistroVersion = $ContainerDistroVersion
    ContainerArchitecture = $ContainerArchitecture
    ContainerPackageArchitecture = $ContainerPackageArchitecture
    ContainerLibc = $ContainerLibc
    PowerShellVersion = $PowerShellVersion
    PowerShellArchiveSha256 = $PowerShellArchiveSha256
    OpenCvExtraCMakeArgs = $OpenCvExtraCMakeArgs
    OpenCvSourcePatchEvidence = $OpenCvSourcePatchEvidence
    OpenCvSourcePatches = @($auditedSourcePatches)
    OpenCvSourcePatchTools = @(if ($OpenCvVersion -eq '5.1.0') {
        foreach ($tool in @('scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1', 'scripts/Apply-LibPng51StreamPatch.ps1')) {
            $toolText = [IO.File]::ReadAllText((Join-Path $repoRoot $tool)).Replace("`r`n", "`n")
            [ordered]@{ Path = $tool; CanonicalBytes = [Text.Encoding]::UTF8.GetByteCount($toolText);
                CanonicalSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($toolText))).ToLowerInvariant() }
        }
    })
    RuntimeProfile = $RuntimeProfile
    RuntimeProfilePackageIdSuffix = Get-OptionalStringProperty -InputObject $profileDefinition -Name "packageIdSuffix"
    BuildList = Get-OptionalStringProperty -InputObject $profileDefinition -Name "buildList"
    OpenCvVersion = $OpenCvVersion
    GenericLinuxPreview = [bool]$GenericLinuxPreview
    GenericLinuxDependencyPolicy = if ($GenericLinuxPreview) { "bundled-codecs-bundled-protobuf-glibc-cxx-system-only-v2" } else { "" }
    SyntheticRuntimeInputs = $false
    ArtifactLayout = [ordered]@{
        NativeWrapper = "native-wrapper"
        OpenCvRuntime = "opencv-runtime"
        OpenCvSource = "opencv-source"
        OpenCvInstall = if ([string]::IsNullOrWhiteSpace($openCvInstallPath)) { "" } else { "opencv-install" }
    }
    RequiredModules = @($profileDefinition.modules)
    InputRoots = [ordered]@{
        NativeRuntimeDir = $nativeRuntimePath
        OpenCvRuntimeDir = $openCvRuntimePath
        OpenCvSourceDir = $openCvSourcePath
        OpenCvContribSourceDir = $openCvContribSourcePath
        OpenCvInstallDir = $openCvInstallPath
    }
    NativeLoaderFiles = @($nativeEntries)
    RuntimeFiles = @($runtimeEntries)
    LicenseFiles = @($licenseEntries)
}

$manifestPath = Join-Path $artifactRootFullPath "runtime-input.provenance.json"
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[System.IO.File]::WriteAllText($manifestPath, (($manifest | ConvertTo-Json -Depth 8) + [System.Environment]::NewLine), $utf8NoBom)

Write-Host "Runtime input artifact directory: $artifactRootFullPath"
Write-Host "Runtime input artifact name: runtime-input-$Rid-$RuntimeProfile"
Write-Host "Runtime input provenance: $manifestPath"
