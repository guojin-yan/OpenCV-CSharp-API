param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path,
    [string]$DotNetPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
if ($null -eq $pwsh) {
    throw "pwsh was not found. Project invariant checks require PowerShell 7+."
}

$userHome = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
$dotnetExecutableName = if ($IsWindows) { "dotnet.exe" } else { "dotnet" }
$userDotNet = if ([string]::IsNullOrWhiteSpace($userHome)) { "" } else { Join-Path $userHome ".dotnet/$dotnetExecutableName" }
if ([string]::IsNullOrWhiteSpace($DotNetPath) -and
    -not [string]::IsNullOrWhiteSpace($userDotNet) -and
    (Test-Path -LiteralPath $userDotNet -PathType Leaf)) {
    $DotNetPath = $userDotNet
}
if ([string]::IsNullOrWhiteSpace($DotNetPath)) {
    $dotnet = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($null -ne $dotnet) {
        $DotNetPath = $dotnet.Source
    }
}
if ([string]::IsNullOrWhiteSpace($DotNetPath) -or -not (Test-Path -LiteralPath $DotNetPath -PathType Leaf)) {
    throw "dotnet was not found. Project invariant checks require the repository-pinned .NET SDK."
}
$DotNetPath = (Resolve-Path -LiteralPath $DotNetPath).Path
$dotnetDirectory = Split-Path -Parent $DotNetPath

function Invoke-InvariantGuard {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,
        [string[]]$Arguments = @()
    )

    if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
        throw "Invariant guard script was not found: $ScriptPath"
    }

    Write-Host "==> $Name"
    & $pwsh.Source -NoProfile -File $ScriptPath @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Invariant guard failed: $Name"
    }

    Write-Host "<== $Name passed"
}

$guards = @(
    [pscustomobject]@{
        Name = "AVIF managed evolution with immutable Linux package sources"
        Script = Join-Path $repo "scripts/Test-AvifIcc51HistoricalPackageScope.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Repository archive text and metadata scan scope"
        Script = Join-Path $repo "scripts/Test-RepositoryScanScope.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 AVIF primary ICC managed transition evidence"
        Script = Join-Path $repo "scripts/Test-AvifIcc51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Version-neutral naming"
        Script = Join-Path $repo "scripts/Test-VersionNeutralNaming.ps1"
        Arguments = @("-RepoRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Managed native interop neutrality"
        Script = Join-Path $repo "scripts/Test-ManagedNativeInteropNeutrality.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Build-info/runtime metadata consistency"
        Script = Join-Path $repo "scripts/Test-BuildInfoRuntimeMetadataConsistency.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Public API namespace neutrality"
        Script = Join-Path $repo "scripts/Test-PublicApiNamespaceNeutrality.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Consumer-facing naming"
        Script = Join-Path $repo "scripts/Test-ConsumerFacingNaming.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Package install consumer surface"
        Script = Join-Path $repo "scripts/Test-PackageInstallConsumerSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Package metadata neutrality"
        Script = Join-Path $repo "scripts/Test-PackageMetadataNeutrality.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Image adapter license gate"
        Script = Join-Path $repo "scripts/Test-ImageAdapterLicenseGate.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Managed package isolated artifact surface"
        Script = Join-Path $repo "scripts/Test-ManagedPackageIsolatedArtifactSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Managed package representative API compile surface"
        Script = Join-Path $repo "scripts/Test-ManagedPackageStandaloneLocalConsumerCompile.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Release package artifact surface"
        Script = Join-Path $repo "scripts/Test-ReleasePackageArtifactSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Path/artifact naming"
        Script = Join-Path $repo "scripts/Test-PathArtifactNaming.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Documentation surface neutrality"
        Script = Join-Path $repo "scripts/Test-DocumentationSurfaceNeutrality.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Release notes and changelog contract"
        Script = Join-Path $repo "scripts/Test-ReleaseNotesContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Documentation toolchain reproducibility"
        Script = Join-Path $repo "scripts/Test-DocumentationToolchainReproducibility.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Sample model asset contract"
        Script = Join-Path $repo "scripts/Test-SampleModelAssetContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = ".NET SDK toolchain reproducibility"
        Script = Join-Path $repo "scripts/Test-DotNetSdkToolchainReproducibility.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = ".NET installer supply-chain boundary"
        Script = Join-Path $repo "scripts/Test-DotNetInstallerSupplyChainBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Workflow container image supply-chain boundary"
        Script = Join-Path $repo "scripts/Test-WorkflowContainerImageSupplyChainBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Microsoft package-feed trust boundary"
        Script = Join-Path $repo "scripts/Test-MicrosoftPackageFeedTrustBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "PowerShell toolchain reproducibility"
        Script = Join-Path $repo "scripts/Test-PowerShellToolchainReproducibility.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Workflow invariant coverage"
        Script = Join-Path $repo "scripts/Test-WorkflowInvariantCoverage.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "GitHub Action supply-chain boundary"
        Script = Join-Path $repo "scripts/Test-GitHubActionSupplyChainBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "GitHub workflow permissions"
        Script = Join-Path $repo "scripts/Test-GitHubWorkflowPermissions.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Workflow PowerShell syntax"
        Script = Join-Path $repo "scripts/Test-WorkflowPowerShellSyntax.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Workflow Bash syntax"
        Script = Join-Path $repo "scripts/Test-WorkflowBashSyntax.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime package neutrality"
        Script = Join-Path $repo "scripts/Test-RuntimePackageNeutrality.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime RID package template scalability"
        Script = Join-Path $repo "scripts/Test-RuntimeRidPackageTemplateScalability.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime RID consumer selection surface"
        Script = Join-Path $repo "scripts/Test-RuntimeRidConsumerSelectionSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime package availability/fallback guidance"
        Script = Join-Path $repo "scripts/Test-RuntimePackageAvailabilityFallbackGuidance.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime fallback command/path consistency"
        Script = Join-Path $repo "scripts/Test-RuntimeFallbackCommandPathConsistency.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime native copy property propagation"
        Script = Join-Path $repo "scripts/Test-RuntimeNativeCopyPropertyPropagation.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime staging dry-run isolation"
        Script = Join-Path $repo "scripts/Test-RuntimeStagingDryRunIsolation.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime pack stage-forwarding isolation"
        Script = Join-Path $repo "scripts/Test-RuntimePackStageForwardingIsolation.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime release-candidate preflight"
        Script = Join-Path $repo "scripts/Test-RuntimeReleaseCandidatePreflightGuard.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Release support contract"
        Script = Join-Path $repo "scripts/Test-ReleaseSupportContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Lifecycle refresh runtime matrix"
        Script = Join-Path $repo "scripts/Test-LifecycleRefreshRuntimeMatrix.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Lifecycle refresh candidate producer surface"
        Script = Join-Path $repo "scripts/Test-LifecycleRefreshCandidateProducerSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Lifecycle refresh candidate package surface"
        Script = Join-Path $repo "scripts/Test-LifecycleRefreshCandidatePackageSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Generic Linux RID feasibility contract"
        Script = Join-Path $repo "scripts/Test-GenericLinuxFeasibilityContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Generic Linux preview matrix"
        Script = Join-Path $repo "scripts/Test-GenericLinuxPreviewMatrix.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Generic Linux preview package surface"
        Script = Join-Path $repo "scripts/Test-GenericLinuxPreviewPackageSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Generic Linux preview repository provenance"
        Script = Join-Path $repo "scripts/Test-GenericLinuxPreviewRepositoryProvenance.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Generic Linux ARM64 preview matrix"
        Script = Join-Path $repo "scripts/Test-GenericLinuxArm64PreviewMatrix.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Generic Linux ARM64 preview package surface"
        Script = Join-Path $repo "scripts/Test-GenericLinuxArm64PreviewPackageSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Headless runtime profile contract"
        Script = Join-Path $repo "scripts/Test-HeadlessRuntimeProfileContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Headless candidate evidence"
        Script = Join-Path $repo "scripts/Test-HeadlessCandidateEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Generic Linux musl feasibility contract"
        Script = Join-Path $repo "scripts/Test-GenericLinuxMuslFeasibilityContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Domestic platform certification matrix"
        Script = Join-Path $repo "scripts/Test-DomesticPlatformCertificationMatrix.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCL T-API UMat boundary contract"
        Script = Join-Path $repo "scripts/Test-OpenClTapiUmatContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Capabilities JSON contract"
        Script = Join-Path $repo "scripts/Test-CapabilitiesJsonContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Capability profile evidence"
        Script = Join-Path $repo "scripts/Test-CapabilityProfileEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 isolated modern API evidence"
        Script = Join-Path $repo "scripts/Test-ModernApi51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Codec writer native evidence"
        Script = Join-Path $repo "scripts/Test-CodecWriterNativeEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Codec writer allocation evidence"
        Script = Join-Path $repo "scripts/Test-CodecWriterAllocationEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Codec benchmark harness"
        Script = Join-Path $repo "scripts/Test-CodecBenchmarkHarness.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Video/DNN scenario benchmark harness"
        Script = Join-Path $repo "scripts/Test-ScenarioBenchmarkHarness.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Image preflight mutation corpus"
        Script = Join-Path $repo "scripts/Test-ImagePreflightMutationCorpus.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Image preflight fuzz evidence"
        Script = Join-Path $repo "scripts/Test-ImagePreflightFuzzEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native codec mutation evidence"
        Script = Join-Path $repo "scripts/Test-CodecNativeMutationAllEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native codec coverage-guided fuzz contract"
        Script = Join-Path $repo "scripts/Test-CodecNativeLibfuzzerWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Typed Mat benchmark harness"
        Script = Join-Path $repo "scripts/Test-TypedMatBenchmarkHarness.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "NativeAOT trim single-file smoke"
        Script = Join-Path $repo "scripts/Test-NativeAotSmoke.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "NativeAOT smoke evidence"
        Script = Join-Path $repo "scripts/Test-NativeAotSmokeEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "NativeAOT trim warning ledger"
        Script = Join-Path $repo "scripts/Test-NativeAotTrimWarningLedger.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Performance benchmark evidence"
        Script = Join-Path $repo "scripts/Test-PerformanceBenchmarkEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Video/DNN benchmark evidence"
        Script = Join-Path $repo "scripts/Test-VideoDnnBenchmarkEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "PERF-001 relative regression baseline"
        Script = Join-Path $repo "scripts/Test-PerformanceRegressionBaseline.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 package-bound performance evidence"
        Script = Join-Path $repo "scripts/Test-Performance51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo, "-BaselinePath", "packaging/performance/perf-001-avif-icc-5.1.0-before.json", "-CandidatePath", "packaging/performance/perf-001-avif-icc-5.1.0-after.json")
    },
    [pscustomobject]@{
        Name = "OpenCV ELF SONAME workflow compatibility"
        Script = Join-Path $repo "scripts/Test-OpenCvElfSonameSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 local Linux preview package/consumer evidence"
        Script = Join-Path $repo "scripts/Test-LocalLinux51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 local three-distro preview consumer evidence"
        Script = Join-Path $repo "scripts/Test-LocalLinux51DistroEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 Linux package VideoIO and ONNX execution evidence"
        Script = Join-Path $repo "scripts/Test-LocalLinux51ModuleEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 Linux NativeAOT package execution evidence"
        Script = Join-Path $repo "scripts/Test-LocalLinux51AotEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 Linux Full and Mini headless candidate evidence"
        Script = Join-Path $repo "scripts/Test-Linux51HeadlessEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 Linux build-bound third-party candidate evidence"
        Script = Join-Path $repo "scripts/Test-Linux51ThirdPartyEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 Fedora 44 source and package consumer evidence"
        Script = Join-Path $repo "scripts/Test-LocalFedora51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 hosted lifecycle candidate package and native consumer evidence"
        Script = Join-Path $repo "scripts/Test-LifecycleRefreshHosted51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 hosted ARM64 preview source package and native consumer evidence"
        Script = Join-Path $repo "scripts/Test-GenericLinuxArm64Hosted51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 hosted Linux NativeAOT package consumer evidence"
        Script = Join-Path $repo "scripts/Test-HostedLinux51AotEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Windows x86 5.1 hosted evidence"
        Script = Join-Path $repo "scripts/Test-WindowsX8651Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Windows x64 5.1 hosted evidence"
        Script = Join-Path $repo "scripts/Test-WindowsX6451Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 native Windows ARM64 source package and AOT evidence"
        Script = Join-Path $repo "scripts/Test-WindowsArm6451Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 native Windows x64 preview workflow"
        Script = Join-Path $repo "scripts/Test-WindowsX6451PreviewWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 Windows x86 Full WoW64 preview workflow"
        Script = Join-Path $repo "scripts/Test-WindowsX8651PreviewWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 native Windows ARM64 preview workflow"
        Script = Join-Path $repo "scripts/Test-WindowsArm6451PreviewWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 hosted Linux NativeAOT preview workflow"
        Script = Join-Path $repo "scripts/Test-HostedLinux51AotWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 hosted x64 preview source package and native consumer evidence"
        Script = Join-Path $repo "scripts/Test-GenericLinuxHosted51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Typed Mat target-framework matrix"
        Script = Join-Path $repo "scripts/Test-TypedMatTargetFrameworks.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Typed Mat native lifetime evidence"
        Script = Join-Path $repo "scripts/Test-TypedMatNativeLifetimeEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Typed Mat owner/lifetime TFM matrix"
        Script = Join-Path $repo "scripts/Test-TypedMatOwnerLifetimeMatrix.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Async video owner contract"
        Script = Join-Path $repo "scripts/Test-AsyncVideoOwnerContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "DNN diagnostics contract"
        Script = Join-Path $repo "scripts/Test-DnnDiagnosticsContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Image format policy"
        Script = Join-Path $repo "scripts/Test-ImageFormatPolicy.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Modern API preview samples"
        Script = Join-Path $repo "scripts/Test-ModernApiPreviewSamples.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Platform probe sample"
        Script = Join-Path $repo "scripts/Test-PlatformProbeSample.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "v5.1.0 compatibility change ledger"
        Script = Join-Path $repo "scripts/Test-V510ChangeLedger.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Codec buffer lease prototype boundary"
        Script = Join-Path $repo "scripts/Test-CodecBufferLeasePrototype.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "API/ABI baseline contract"
        Script = Join-Path $repo "scripts/Test-ApiAbiBaselineContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native-to-managed binding map"
        Script = Join-Path $repo "scripts/Test-NativeManagedBindingMap.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Configured upstream map suite"
        Script = Join-Path $repo "scripts/Test-UpstreamMapCatalog.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 DNN upstream map"
        Script = Join-Path $repo "scripts/Test-Dnn51UpstreamMap.ps1"
        Arguments = @("-RepositoryRoot", $repo, "-DotNetPath", $DotNetPath)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 shared upstream map refresh"
        Script = Join-Path $repo "scripts/Test-UpstreamMap51.ps1"
        Arguments = @("-RepositoryRoot", $repo, "-DotNetPath", $DotNetPath)
    },
    [pscustomobject]@{
        Name = "VideoIO registry surface"
        Script = Join-Path $repo "scripts/Test-VideoIORegistrySurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Release candidate provenance"
        Script = Join-Path $repo "scripts/Test-ReleaseCandidateProvenance.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Release readiness contract"
        Script = Join-Path $repo "scripts/Test-ReleaseReadinessContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Release package SPDX SBOM"
        Script = Join-Path $repo "scripts/Test-ReleasePackageSbom.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 local package-bound SBOM evidence"
        Script = Join-Path $repo "scripts/Test-LocalPackageSbom51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 hosted Windows package-bound SBOM evidence"
        Script = Join-Path $repo "scripts/Test-HostedWindows51PackageSbom.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 hosted Windows security package SPDX inventory"
        Script = Join-Path $repo "scripts/Test-HostedWindows51SecurityPackageSbom.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Windows MSVC build input retention"
        Script = Join-Path $repo "scripts/Test-WindowsBuildInputRetention.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 hosted MSVC input evidence"
        Script = Join-Path $repo "scripts/Test-Windows51BuildInputEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 Windows component input provenance"
        Script = Join-Path $repo "scripts/Test-Windows51ComponentEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 Windows package notice supplements"
        Script = Join-Path $repo "scripts/Test-Windows51ThirdPartyEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Protobuf 5.1 build-bound security review"
        Script = Join-Path $repo "scripts/Test-Protobuf51SecurityEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Protobuf 5.1 reviewed security patch"
        Script = Join-Path $repo "scripts/Test-Protobuf51SecurityPatch.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux 5.1 refreshed security package NativeAOT execution evidence"
        Script = Join-Path $repo "scripts/Test-HostedLinux51SecurityRefreshAotEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux 5.1 security package NativeAOT execution evidence"
        Script = Join-Path $repo "scripts/Test-HostedLinux51SecurityAotEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Alpine 5.1 security rebuild and isolated package evidence"
        Script = Join-Path $repo "scripts/Test-HostedAlpine51SecurityEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Fedora 5.1 security rebuild and isolated package evidence"
        Script = Join-Path $repo "scripts/Test-HostedFedora51SecurityEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Android ARM64 5.1 original cross-build package and APK evidence"
        Script = Join-Path $repo "scripts/Test-Android51Arm64BuildEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Android ARM32 5.1 original cross-build package and APK evidence"
        Script = Join-Path $repo "scripts/Test-Android51Arm32BuildEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Android x86 5.1 original package APK and emulator evidence"
        Script = Join-Path $repo "scripts/Test-Android51X86PreviewEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Android x64 5.1 original package APK and emulator evidence"
        Script = Join-Path $repo "scripts/Test-Android51PreviewEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Android x64 5.1 package and emulator preview boundary"
        Script = Join-Path $repo "scripts/Test-Android51PreviewWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Local Linux headless 5.1 NativeAOT exact-package execution evidence"
        Script = Join-Path $repo "scripts/Test-Headless51AotEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Linux headless 5.1 original packages and independent consumer evidence"
        Script = Join-Path $repo "scripts/Test-HostedLinux51HeadlessEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Linux headless 5.1 candidate workflow"
        Script = Join-Path $repo "scripts/Test-HostedLinux51HeadlessWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Fedora Full and Mini 5.1 security workflow boundary"
        Script = Join-Path $repo "scripts/Test-HostedFedora51SecurityWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Hosted Alpine Full and Mini 5.1 security workflow boundary"
        Script = Join-Path $repo "scripts/Test-HostedAlpine51SecurityWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Local Alpine Full and Mini 5.1 security NativeAOT evidence"
        Script = Join-Path $repo "scripts/Test-Alpine51SecurityAotEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Local Alpine Mini 5.1 shared-upstream security package evidence"
        Script = Join-Path $repo "scripts/Test-Alpine51MiniSecurityEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Local Alpine Full 5.1 security build and package evidence"
        Script = Join-Path $repo "scripts/Test-Alpine51SecurityEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux ARM64 5.1 security package NativeAOT execution evidence"
        Script = Join-Path $repo "scripts/Test-HostedLinux51Arm64SecurityAotEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux ARM64 5.1 security package NativeAOT workflow"
        Script = Join-Path $repo "scripts/Test-HostedLinux51Arm64SecurityAotWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux ARM64 5.1 hosted security rebuild evidence"
        Script = Join-Path $repo "scripts/Test-HostedLinux51Arm64SecurityEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux ARM64 5.1 native security rebuild workflow"
        Script = Join-Path $repo "scripts/Test-HostedLinux51Arm64SecurityWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux 5.1 security package NativeAOT workflow"
        Script = Join-Path $repo "scripts/Test-HostedLinux51SecurityAotWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux 5.1 hosted x64 security rebuild evidence"
        Script = Join-Path $repo "scripts/Test-HostedLinux51SecurityEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux 5.1 refreshed hosted package provenance evidence"
        Script = Join-Path $repo "scripts/Test-HostedLinux51SecurityRefreshEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux 5.1 hosted security package SPDX inventory"
        Script = Join-Path $repo "scripts/Test-HostedLinux51SecurityPackageSbom.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Linux 5.1 hosted x64 security workflow"
        Script = Join-Path $repo "scripts/Test-HostedLinux51SecurityWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Windows 5.1 ARM64 and x86 security workflow"
        Script = Join-Path $repo "scripts/Test-Windows51SecurityWorkflow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Protobuf 5.1 hosted Windows x64 security rebuild"
        Script = Join-Path $repo "scripts/Test-HostedProtobuf51Evidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Protobuf 5.1 hosted Windows ARM64 and x86 security rebuild"
        Script = Join-Path $repo "scripts/Test-Windows51SecurityEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Protobuf 5.1 rebuilt security candidates"
        Script = Join-Path $repo "scripts/Test-Protobuf51RemediationEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 default source patch flow"
        Script = Join-Path $repo "scripts/Test-Default51SourcePatchFlow.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "OpenCV 5.1 default patch flow evidence"
        Script = Join-Path $repo "scripts/Test-Default51PatchFlowEvidence.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Release signing boundary"
        Script = Join-Path $repo "scripts/Test-ReleaseSigningBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "NuGet.org repository-signing boundary"
        Script = Join-Path $repo "scripts/Test-NuGetRepositorySigningBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Public feed verification contract"
        Script = Join-Path $repo "scripts/Test-PublicFeedVerificationContract.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Release change-control record"
        Script = Join-Path $repo "scripts/Test-ReleaseChangeControlRecord.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Final release candidate closeout"
        Script = Join-Path $repo "scripts/Test-ReleaseCandidateFinalCloseout.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Release package reproducibility"
        Script = Join-Path $repo "scripts/Test-ReleasePackageReproducibility.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Real runtime pack input boundary"
        Script = Join-Path $repo "scripts/Test-RealRuntimePackInputBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Real runtime input producer surface"
        Script = Join-Path $repo "scripts/Test-RealRuntimeInputProducerSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native runtime profile boundary"
        Script = Join-Path $repo "scripts/Test-NativeRuntimeProfileBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime package local consumer restore"
        Script = Join-Path $repo "scripts/Test-RuntimePackageLocalConsumerRestore.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Managed/runtime package-pair local consumer"
        Script = Join-Path $repo "scripts/Test-ManagedRuntimePackagePairLocalConsumer.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Targeted real pack consumer verification"
        Script = Join-Path $repo "scripts/Test-TargetedPackConsumerVerificationSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime availability workflow/release surface"
        Script = Join-Path $repo "scripts/Test-RuntimeAvailabilityWorkflowReleaseSurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Real native runtime build matrix coverage"
        Script = Join-Path $repo "scripts/Test-RealNativeRuntimeBuildMatrixCoverage.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime package docs discoverability"
        Script = Join-Path $repo "scripts/Test-RuntimePackageDocsDiscoverability.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native header package boundary"
        Script = Join-Path $repo "scripts/Test-NativeHeaderPackageBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native CMake target/export boundary"
        Script = Join-Path $repo "scripts/Test-NativeCMakeTargetExportBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native CTest/output naming boundary"
        Script = Join-Path $repo "scripts/Test-NativeCTestOutputNamingBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native ABI export audit boundary"
        Script = Join-Path $repo "scripts/Test-NativeAbiExportAuditBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native runtime-root/PATH copy boundary"
        Script = Join-Path $repo "scripts/Test-NativeRuntimeRootPathCopyBoundary.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Runtime doc link integrity"
        Script = Join-Path $repo "scripts/Test-RuntimeDocLinkIntegrity.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "No unpublished compatibility surface"
        Script = Join-Path $repo "scripts/Test-NoUnpublishedCompatibilitySurface.ps1"
        Arguments = @("-RepositoryRoot", $repo)
    },
    [pscustomobject]@{
        Name = "Native ABI manifest generated-file freshness"
        Script = Join-Path $repo "scripts/Generate-NativeAbiManifest.ps1"
        Arguments = @("-RepositoryRoot", $repo, "-Check")
    }
)

$oldPath = $env:PATH
try {
    $env:PATH = $dotnetDirectory + [System.IO.Path]::PathSeparator + $oldPath

    foreach ($guard in $guards) {
        Invoke-InvariantGuard `
            -Name $guard.Name `
            -ScriptPath $guard.Script `
            -Arguments @($guard.Arguments)
    }
}
finally {
    $env:PATH = $oldPath
}

Write-Host "Project invariant guard suite passed. Guards run: $($guards.Count)."
