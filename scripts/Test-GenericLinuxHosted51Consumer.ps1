[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArtifactRoot,
    [Parameter(Mandatory)][ValidateSet('ubuntu.22.04-x64', 'debian.12-x64', 'fedora.40-x64')][string]$ConsumerRid,
    [Parameter(Mandatory)][ValidateSet('full', 'mini')][string]$RuntimeProfile,
    [Parameter(Mandatory)][string]$ExpectedPackageVersion,
    [Parameter(Mandatory)][string]$OpenCvVersion,
    [Parameter(Mandatory)][ValidateSet('net8.0', 'net10.0')][string]$ConsumerTargetFramework,
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$artifact = (Resolve-Path -LiteralPath $ArtifactRoot).Path
$matrixPath = 'packaging/runtime/runtime-generic-linux-preview-matrix.json'
$matrix = Get-Content -LiteralPath (Join-Path $repo $matrixPath) -Raw | ConvertFrom-Json
if (-not $IsLinux -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne [Runtime.InteropServices.Architecture]::X64 -or
    (& uname -m) -cne 'x86_64' -or $env:RUNNER_ARCH -cne 'X64') { throw 'x64 preview evidence requires a native GitHub x64 runner and an x86-64 Linux process.' }
if ($matrix.status -cne 'preview-only' -or $matrix.targetRid -cne 'linux-x64' -or $matrix.publicationAllowed -or $matrix.activePackageIdentityAllowed) {
    throw 'x64 consumers require the isolated, non-publishable preview matrix.'
}
foreach ($name in @('LD_LIBRARY_PATH', 'OPENCV_RUNTIME_ROOT')) {
    if (-not [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable($name))) { throw "Producer loader override is forbidden: $name" }
}
$profile = @($matrix.profiles | Where-Object name -CEQ $RuntimeProfile)[0]
$consumer = @($matrix.consumers | Where-Object rid -CEQ $ConsumerRid)[0]
$os = @{}
foreach ($line in [IO.File]::ReadAllLines('/etc/os-release')) {
    if ($line -match '^([A-Z_]+)=(.*)$') { $os[$Matches[1]] = $Matches[2].Trim('"') }
}
if ($os.ID -cne $consumer.distro -or ($os.VERSION_ID -cne $consumer.distroVersion -and -not $os.VERSION_ID.StartsWith($consumer.distroVersion + '.'))) {
    throw 'Actual x64 consumer distribution differs from the matrix.'
}
$managed = @(Get-ChildItem -LiteralPath (Join-Path $artifact 'nupkg-managed') -Filter '*.nupkg' -File)
$runtime = @(Get-ChildItem -LiteralPath (Join-Path $artifact $profile.artifactName) -Filter '*.nupkg' -File)
if ($managed.Count -ne 1 -or $runtime.Count -ne 1) { throw 'Exactly one managed and one selected x64 preview package are required.' }
$temporaryRoot = Join-Path ([IO.Path]::GetTempPath()) ('opencv-arm64-consumer-' + [Guid]::NewGuid().ToString('N'))
$evidenceName = "generic-linux-preview-consumer-evidence-$ConsumerRid-$RuntimeProfile-$ConsumerTargetFramework"
$logPath = Join-Path $artifact "$evidenceName.log"
$nativeFiles = [Collections.Generic.List[object]]::new()
function Invoke-Tool([string]$Name, [string[]]$Arguments) {
    $output = @(& $Name @Arguments 2>&1 | ForEach-Object { $_.ToString() })
    if ($LASTEXITCODE -ne 0) { throw "$Name failed: $($output -join "`n")" }
    $output -join "`n"
}
function Get-Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
try {
    [IO.Directory]::CreateDirectory($temporaryRoot) | Out-Null
    $nativeRoot = Join-Path $temporaryRoot 'native'
    [IO.Directory]::CreateDirectory($nativeRoot) | Out-Null
    $archive = [IO.Compression.ZipFile]::OpenRead($runtime[0].FullName)
    try {
        foreach ($entry in @($archive.Entries | Where-Object { $_.FullName.StartsWith('runtimes/linux-x64/native/', [StringComparison]::Ordinal) -and -not $_.FullName.EndsWith('/') })) {
            $name = [IO.Path]::GetFileName($entry.FullName)
            if ($entry.FullName -cne "runtimes/linux-x64/native/$name") { throw 'Unsafe native archive entry.' }
            $destination = Join-Path $nativeRoot $name
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destination, $false)
            $nativeFiles.Add([ordered]@{ name = $name; bytes = $entry.Length; sha256 = Get-Hash $destination })
        }
    } finally { $archive.Dispose() }
    $soversion = & (Join-Path $repo 'scripts/Get-OpenCvElfSoversion.ps1') -OpenCvVersion $OpenCvVersion
    $expectedNames = @('libJYPPX.OpenCV.Native.so') + @($profile.modules | ForEach-Object { "libopencv_$_.so"; "libopencv_$_.so.$soversion"; "libopencv_$_.so.$OpenCvVersion" })
    if ((@($nativeFiles.name | Sort-Object) -join '|') -cne (@($expectedNames | Sort-Object) -join '|')) { throw 'x64 native package closure differs from the selected profile.' }
    $canonical = @('libJYPPX.OpenCV.Native.so') + @($profile.modules | ForEach-Object { "libopencv_$_.so.$OpenCvVersion" })
    $requiredSymbolMaxima = [ordered]@{ GLIBC = '0.0'; GLIBCXX = '0.0'; CXXABI = '0.0' }
    foreach ($name in $canonical) {
        $path = Join-Path $nativeRoot $name
        $header = Invoke-Tool 'readelf' @('-h', $path)
        if ($header -notmatch 'Machine:\s+Advanced Micro Devices X86-64' -or $header -notmatch 'Class:\s+ELF64') { throw "Non-x86-64 ELF: $name" }
        $dynamic = Invoke-Tool 'readelf' @('-d', $path)
        $paths = @([regex]::Matches($dynamic, '\((?:RPATH|RUNPATH)\).*?\[(?<path>[^]]*)\]') | ForEach-Object { $_.Groups['path'].Value })
        if ($paths.Count -ne 1 -or $paths[0] -cne '$ORIGIN') { throw "x64 ELF must resolve packaged libraries through the exact ORIGIN path: $name" }
        $needed = @([regex]::Matches($dynamic, '\(NEEDED\).*?\[(?<name>[^]]*)\]') | ForEach-Object { $_.Groups['name'].Value })
        if (@($needed | Where-Object { $_ -match '(?i)^lib(jpeg|png|tiff|webp|openjp2|jasper|openexr|iex|imath|ilm|gstreamer|gtk|v4l|protobuf|z\.|avif|aom|avcodec|avformat|avutil|avdevice|swscale|swresample|postproc|va\.|opencl|tbb|lapack|blas)' }).Count -gt 0) {
            throw "x64 preview has an external codec/backend dependency: $name"
        }
        if ($name -ceq 'libJYPPX.OpenCV.Native.so') {
            $expectedDependencies = @($profile.modules | ForEach-Object { "libopencv_$_.so.$soversion" } | Sort-Object)
            if ((@($needed | Where-Object { $_.StartsWith('libopencv_', [StringComparison]::Ordinal) } | Sort-Object) -join '|') -cne ($expectedDependencies -join '|')) {
                throw 'x64 wrapper direct OpenCV dependency closure drifted.'
            }
        }
        $dependencies = Invoke-Tool 'ldd' @($path)
        if ($dependencies -match 'not found|Error loading|Error relocating') { throw "x64 package has missing runtime dependencies: $name" }
        $symbols = Invoke-Tool 'readelf' @('--version-info', $path)
        foreach ($floor in @(@('GLIBC', '2.35'), @('GLIBCXX', '3.4.30'), @('CXXABI', '1.3.13'))) {
            foreach ($match in [regex]::Matches($symbols, "\b$($floor[0])_(?<version>\d+\.\d+(?:\.\d+)?)\b")) {
                if ([version]$match.Groups['version'].Value -gt [version]$requiredSymbolMaxima[$floor[0]]) { $requiredSymbolMaxima[$floor[0]] = $match.Groups['version'].Value }
                if ([version]$match.Groups['version'].Value -gt [version]$floor[1]) { throw "x64 ELF symbol requirement exceeds $($floor[0])_$($floor[1]): $name" }
            }
        }
    }
    $sdkMajor = if ($ConsumerTargetFramework -ceq 'net8.0') { 8 } else { 10 }
    $sdks = @(& dotnet --list-sdks | ForEach-Object { if ($_ -match "^($sdkMajor\.\d+\.\d+)\s") { [version]$Matches[1] } } | Sort-Object -Descending)
    if ($LASTEXITCODE -ne 0 -or $sdks.Count -eq 0) { throw 'A matching installed x64 SDK is required for this consumer framework.' }
    $sdkVersion = $sdks[0].ToString()
    [IO.File]::WriteAllText((Join-Path $temporaryRoot 'global.json'), ((@{ sdk = @{ version = $sdkVersion; rollForward = 'disable' } } | ConvertTo-Json) + "`n"), [Text.UTF8Encoding]::new($false))
    $arguments = @('-NoProfile', '-File', (Join-Path $repo 'scripts/Test-GitHubPackConsumerRestoreSurface.ps1'),
        '-ArtifactRoot', $artifact, '-ExpectedPackageVersion', $ExpectedPackageVersion, '-ExpectedSyntheticRuntimeInputs', 'false',
        '-SelectedRid', 'linux-x64', '-SelectedRuntimeProfile', $RuntimeProfile, '-ConsumerRuntimeRidOverride', $ConsumerRid,
        '-RuntimePackageIdOverride', $profile.packageId, '-RuntimeAssetRidOverride', 'linux-x64', '-RuntimePackageMatrix', $matrixPath,
        '-RepositoryRoot', $repo, '-OpenCvVersion', $OpenCvVersion, '-ConsumerTargetFramework', $ConsumerTargetFramework, '-RunNativeSmoke')
    Push-Location -LiteralPath $temporaryRoot
    try {
        "LINUX_X64_PREVIEW_CONSUMER_TOOLCHAIN rid=$ConsumerRid profile=$RuntimeProfile framework=$ConsumerTargetFramework sdk=$sdkVersion architecture=X64 runner_arch=$env:RUNNER_ARCH" | Set-Content -LiteralPath $logPath -Encoding utf8NoBOM
        & pwsh @arguments 2>&1 | ForEach-Object {
            $line = $_.ToString()
            [IO.File]::AppendAllText($logPath, $line + "`n", [Text.UTF8Encoding]::new($false))
            Write-Host $line
        }
        if ($LASTEXITCODE -ne 0) { throw 'x64 native package consumer failed.' }
    } finally { Pop-Location }
    $log = [IO.File]::ReadAllText($logPath)
    $smoke = if ($RuntimeProfile -ceq 'full') { 'core,imgproc,imgcodecs,videoio,dnn,ml_knn' } else { 'core,imgproc,imgcodecs,videoio,not_linked' }
    if (-not $log.Contains("TARGETED_NATIVE_SMOKE_OK $smoke profile=$RuntimeProfile")) { throw 'x64 consumer did not execute the expected native profile smoke.' }
    $evidence = [ordered]@{
        schemaVersion = 1; evidenceKind = 'generic-linux-x64-preview-package-consumer'; status = 'verified-hosted-preview-only'
        publicationAllowed = $false; activeIdentityPromoted = $false; sourceCommit = $env:GITHUB_SHA; packageRunId = $env:GITHUB_RUN_ID
        consumerRid = $ConsumerRid; distro = $os.ID; distroVersion = $os.VERSION_ID; architecture = 'x86_64'; runnerArchitecture = $env:RUNNER_ARCH
        profile = $RuntimeProfile; targetFramework = $ConsumerTargetFramework; sdkVersion = $sdkVersion; openCvVersion = $OpenCvVersion; packageVersion = $ExpectedPackageVersion
        runtimeAssetRid = 'linux-x64'; managedPackageSha256 = Get-Hash $managed[0].FullName; runtimePackageSha256 = Get-Hash $runtime[0].FullName
        nativeFiles = @($nativeFiles | Sort-Object name); nativeSmokeExecuted = $true; canonicalElfFiles = $canonical.Count
        elfAudit = [ordered]@{ machine = 'X86-64'; soname = $soversion; origin = $canonical.Count; missingDependencies = 0; externalDistroDependencies = 0; glibcMaximum = $requiredSymbolMaxima.GLIBC; glibcxxMaximum = $requiredSymbolMaxima.GLIBCXX; cxxabiMaximum = $requiredSymbolMaxima.CXXABI }
        log = [ordered]@{ path = [IO.Path]::GetFileName($logPath); sha256 = Get-Hash $logPath }
    }
    [IO.File]::WriteAllText((Join-Path $artifact "$evidenceName.json"), (($evidence | ConvertTo-Json -Depth 12) + "`n"), [Text.UTF8Encoding]::new($false))
    Write-Host "GENERIC_LINUX_X64_PREVIEW_CONSUMER_OK consumer=$ConsumerRid profile=$RuntimeProfile framework=$ConsumerTargetFramework native_smoke=true elf=true publication=false"
} finally {
    if (Test-Path -LiteralPath $temporaryRoot) { [IO.Directory]::Delete($temporaryRoot, $true) }
}
