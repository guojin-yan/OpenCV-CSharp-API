param(
    [Parameter(Mandatory)][ValidateSet('Produce', 'Consume')][string]$Phase,
    [Parameter(Mandatory)][ValidateSet('full', 'mini')][string]$Profile,
    [Parameter(Mandatory)][string]$OutputRoot,
    [string]$InputRoot = '',
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
trap { Write-Host $_.ScriptStackTrace; throw }
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$contract = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/runtime-windows-x64-51-preview.json') -Raw | ConvertFrom-Json
function Require([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
Require ($IsWindows -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ceq 'X64' -and
    [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString() -ceq 'X64' -and $env:RUNNER_ARCH -ceq 'X64' -and
    $env:PROCESSOR_ARCHITECTURE -ceq 'AMD64' -and [string]::IsNullOrWhiteSpace($env:PROCESSOR_ARCHITEW6432)) 'Native Windows X64 is required; compatibility translation and cross compilation are forbidden.'
Require ($env:GITHUB_ACTIONS -ceq 'true' -and $env:GITHUB_REPOSITORY -ceq 'guojin-yan/OpenCV-CSharp-API' -and
    $contract.status -ceq 'preview-only' -and -not $contract.publicationAllowed -and -not $contract.activeIdentityPromoted -and
    -not $contract.crossCompilationAllowed) 'Expected an authoritative non-publishable hosted preview.'
foreach ($variable in @(Get-ChildItem Env:)) { Require ($variable.Name -cnotmatch '^(OPENCV_|OpenCvSharp|LD_PRELOAD$|LD_LIBRARY_PATH$)') 'Native loader overrides are forbidden.' }
$root = [IO.Path]::GetFullPath($OutputRoot)
Require (-not (Test-Path -LiteralPath $root)) 'The hosted preview output must be fresh.'
[IO.Directory]::CreateDirectory($root) | Out-Null
$work = $root + '-work'
Require (-not (Test-Path -LiteralPath $work)) 'The hosted preview working directory must be fresh.'
[IO.Directory]::CreateDirectory($work) | Out-Null
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_SKIP_FIRST_TIME_EXPERIENCE = '1'
$env:CMAKE_BUILD_PARALLEL_LEVEL = '2'
function Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Save([string]$Path, $Value) { [IO.File]::WriteAllText($Path, (($Value | ConvertTo-Json -Depth 40).Replace("`r`n", "`n") + "`n"), [Text.UTF8Encoding]::new($false)) }
function File-Record([string]$Path, [string]$Base) { [ordered]@{ path = [IO.Path]::GetRelativePath($Base, $Path).Replace('\', '/'); bytes = (Get-Item -LiteralPath $Path).Length; sha256 = Hash $Path } }
function Manifest([string]$Directory) {
    $paths = [string[]]@(Get-ChildItem -LiteralPath $Directory -Recurse -File | ForEach-Object FullName)
    [Array]::Sort($paths, [StringComparer]::Ordinal)
    @($paths | ForEach-Object { File-Record $_ $Directory })
}
function Tool([string]$Command, [string[]]$Arguments, [string]$Prefix, [string]$WorkingDirectory = $repo, [int]$TimeoutSeconds = 1200) {
    $process = [Diagnostics.Process]::new()
    $process.StartInfo.FileName = $Command
    $process.StartInfo.WorkingDirectory = $WorkingDirectory
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    foreach ($argument in $Arguments) { [void]$process.StartInfo.ArgumentList.Add($argument) }
    Require ($process.Start()) 'Cannot start the preview tool.'
    $stdout = $process.StandardOutput.ReadToEndAsync(); $stderr = $process.StandardError.ReadToEndAsync()
    $started = [DateTimeOffset]::UtcNow; $reported = $started; $timedOut = $false
    while (-not $process.WaitForExit(1000)) {
        if (([DateTimeOffset]::UtcNow - $started).TotalSeconds -gt $TimeoutSeconds) { $timedOut = $true; $process.Kill($true); $process.WaitForExit(); break }
        if (([DateTimeOffset]::UtcNow - $reported).TotalSeconds -ge 30) { Write-Host "WINDOWS_X64_51_TOOL_RUNNING phase=$([IO.Path]::GetFileName($Prefix))"; $reported = [DateTimeOffset]::UtcNow }
    }
    $outText = $stdout.GetAwaiter().GetResult(); $errText = $stderr.GetAwaiter().GetResult()
    [IO.File]::WriteAllText($Prefix + '.stdout.log', $outText, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($Prefix + '.stderr.log', $errText, [Text.UTF8Encoding]::new($false))
    Require (-not $timedOut) "Preview tool timed out: $Prefix"
    if ($process.ExitCode -ne 0) { Write-Host (($outText + "`n" + $errText) -split "`n" | Select-Object -Last 25 | Out-String); throw "Preview tool failed: $Prefix exit=$($process.ExitCode)" }
    return $outText.TrimEnd()
}
function Pe-Machine([string]$Path) {
    $data = [IO.File]::ReadAllBytes($Path)
    Require ($data.Length -ge 128 -and $data[0] -eq 77 -and $data[1] -eq 90) 'Invalid PE input.'
    $offset = [BitConverter]::ToInt32($data, 60)
    Require ($offset -ge 64 -and $offset + 24 -le $data.Length -and [BitConverter]::ToUInt32($data, $offset) -eq 17744) 'Invalid PE header.'
    return [int][BitConverter]::ToUInt16($data, $offset + 4)
}
function Native-CMake([string]$BuildDirectory, [string]$Name) {
    $cache = [IO.File]::ReadAllText((Join-Path $BuildDirectory 'CMakeCache.txt'))
    Copy-Item -LiteralPath (Join-Path $BuildDirectory 'CMakeCache.txt') -Destination (Join-Path $root ($Name + '-CMakeCache.txt'))
    Require ($cache.Contains('CMAKE_GENERATOR_TOOLSET:INTERNAL=host=x64') -and $cache.Contains('CMAKE_GENERATOR_PLATFORM:INTERNAL=x64')) 'CMake did not retain its explicitly selected native X64 host toolset.'
    $proofs = @(Get-ChildItem -LiteralPath (Join-Path $BuildDirectory 'CMakeFiles') -Recurse -File -Filter 'CMakeCXXCompiler.cmake')
    Require ($proofs.Count -eq 1) 'Expected one actual CMake C++ compiler identity.'
    $proof = [IO.File]::ReadAllText($proofs[0].FullName)
    Require ($proof -match '(?im)^set\(CMAKE_CXX_COMPILER "([^"]+[\\/]Hostx64[\\/]x64[\\/]cl\.exe)"\)') 'CMake selected a foreign host compiler.'
    $actualCompiler = $Matches[1]
    Require ((Pe-Machine $actualCompiler) -eq 0x8664 -and $proof -cmatch 'CMAKE_CXX_COMPILER_ARCHITECTURE_ID "x64"') 'The actual CMake compiler executable is not X64.'
    Copy-Item -LiteralPath $proofs[0].FullName -Destination (Join-Path $root ($Name + '-CMakeCXXCompiler.cmake'))
}
function Native-Ctest([string]$Output) {
    $passed = [regex]::Matches($Output, '(?m)^([1-3])/3 Test #\1: (JYPPX\.OpenCV\.\S+)[ \t]+\.+[ \t]+Passed[ \t]+[0-9.]+ sec[ \t]*\r?$')
    $indices = @($passed | ForEach-Object { $_.Groups[1].Value }) -join '|'
    $names = @($passed | ForEach-Object { $_.Groups[2].Value }) -join '|'
    return ($indices -ceq '1|2|3' -and
        $names -ceq 'JYPPX.OpenCV.NativeSmoke|JYPPX.OpenCV.NativeAbiGeneratedCheck|JYPPX.OpenCV.NativeAbiExportAudit' -and
        $Output -cmatch '(?m)^100% tests passed(?:, 0 tests failed)? out of 3\r?$')
}
function Native-Toolchain {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    $instances = @(Tool $vswhere @('-latest', '-products', '*', '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-format', 'json') (Join-Path $root 'vswhere') | ConvertFrom-Json)
    Require ($instances.Count -eq 1 -and $instances[0].installationVersion.StartsWith('18.')) 'Visual Studio 18 native X64 tools are required.'
    $vs = $instances[0]
    $cl = @(Get-ChildItem -LiteralPath (Join-Path $vs.installationPath 'VC/Tools/MSVC') -Filter cl.exe -Recurse -File |
        Where-Object FullName -Match '[\\/]bin[\\/]Hostx64[\\/]x64[\\/]cl\.exe$' | Sort-Object FullName -Descending)[0]
    Require ($null -ne $cl -and (Pe-Machine $cl.FullName) -eq 0x8664) 'A native Hostx64/x64 compiler is required.'
    $devcmd = Join-Path $vs.installationPath 'Common7/Tools/VsDevCmd.bat'
    # Read the developer environment in memory; retain only selected tool paths/versions.
    $environmentLines = @(& cmd.exe /d /s /c ('call "' + $devcmd + '" -no_logo -host_arch=x64 -arch=x64 >nul && set'))
    Require ($LASTEXITCODE -eq 0) 'Cannot initialize the native X64 linker environment.'
    foreach ($line in $environmentLines) {
        if ($line -match '^(PATH|INCLUDE|LIB|LIBPATH|VCINSTALLDIR|VCToolsInstallDir|WindowsSdkDir|WindowsSDKVersion|UniversalCRTSdkDir|UCRTVersion)=(.*)$') { [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process') }
    }
    $foreign = '(?i)(?:^|[\\/])(?:mingw(?:32|64)?|msys(?:2|64)?|cygwin(?:64)?)(?:[\\/]|$)'
    $env:PATH = @($env:PATH -split ';' | Where-Object { $_ -and $_ -notmatch $foreign }) -join ';'
    Remove-Item Env:ASM -ErrorAction SilentlyContinue
    # Also set defaults for tools that configure without an explicit generator.
    $env:CMAKE_GENERATOR = 'Visual Studio 18 2026'
    $env:CMAKE_GENERATOR_TOOLSET = 'host=x64'
    $activeCompiler = Get-Command cl.exe -CommandType Application | Select-Object -First 1
    Require ($activeCompiler.Source -ieq $cl.FullName) 'The active compiler is not the selected native X64 tool.'
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $os = Get-CimInstance Win32_OperatingSystem
    Require ([int]$cpu.Architecture -eq 9) 'The actual Windows CPU is not X64.'
    return [ordered]@{ runnerArch = $env:RUNNER_ARCH; processArchitecture = 'X64'; osArchitecture = 'X64'; image = $env:ImageOS;
        imageVersion = $env:ImageVersion; osCaption = $os.Caption; osVersion = $os.Version; cpu = $cpu.Name; cpuArchitecture = [int]$cpu.Architecture;
        visualStudio = $vs.installationVersion; compiler = $cl.FullName; compilerVersion = $cl.VersionInfo.ProductVersion;
        dumpbin = (Join-Path $cl.DirectoryName 'dumpbin.exe'); linker = (Join-Path $cl.DirectoryName 'link.exe'); compilerPeMachine = 0x8664;
        cmakeGeneratorToolset = $env:CMAKE_GENERATOR_TOOLSET }
}
$hostRecord = Native-Toolchain
$commit = (Tool 'git' @('-C', $repo, 'rev-parse', 'HEAD') (Join-Path $root 'source')).Trim()
Require ($commit -ceq $env:GITHUB_SHA) 'The checkout differs from the workflow source commit.'
$sourcePaths = [string[]]@('.github/workflows/windows-x64-51-preview.yml', 'packaging/runtime/runtime-windows-x64-51-preview.json',
    'packaging/runtime/runtime-windows-x64-51-preview.schema.json', 'scripts/HostedWindowsX6451.ps1', 'scripts/Test-WindowsX6451PreviewWorkflow.ps1',
    'tools/HostedWindowsX64PackageSmoke/Program.cs', 'tools/HostedWindowsX64PackageSmoke/consumer.csproj.in', 'scripts/Build-OpenCV.ps1',
    'scripts/Build-Native.ps1', 'scripts/Stage-Runtime.ps1', 'scripts/Pack-Runtime.ps1', 'scripts/Pack-Managed.ps1', 'scripts/PackageVersion.ps1',
    'scripts/Normalize-NuGetPackageDeterminism.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1', 'scripts/Apply-LibPng51StreamPatch.ps1',
    'packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch',
    'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch', 'scripts/Test-WindowsRuntimePeClosure.ps1',
    'packaging/runtime/runtime-package-matrix.json', 'packaging/runtime/JYPPX.OpenCV.runtime/JYPPX.OpenCV.runtime.csproj', 'Directory.Build.props')
[Array]::Sort($sourcePaths, [StringComparer]::Ordinal)
$sourceInputs = @($sourcePaths | ForEach-Object { File-Record (Join-Path $repo $_) $repo })
Save (Join-Path $root 'inputs.json') ([ordered]@{ schemaVersion = 1; profile = $Profile; rid = 'win-x64'; hosted = $true; sourceCommit = $commit;
    runId = $env:GITHUB_RUN_ID; runAttempt = $env:GITHUB_RUN_ATTEMPT; publicationAllowed = $false; activeIdentityPromoted = $false;
    sourceInputs = $sourceInputs; host = $hostRecord })
if ($Phase -ceq 'Produce') {
    $sourceRoot = Join-Path $work 'source'
    [IO.Directory]::CreateDirectory($sourceRoot) | Out-Null
    foreach ($item in @(@('opencv', $contract.upstream.opencvCommit), @('opencv_contrib', $contract.upstream.contribCommit))) {
        if ($item[0] -ceq 'opencv_contrib' -and $Profile -ceq 'mini') { continue }
        $directory = Join-Path $sourceRoot ($item[0] + '-5.1.0')
        [void](Tool 'git' @('-c', 'advice.detachedHead=false', 'clone', '--depth', '1', '--branch', '5.1.0', ('https://github.com/opencv/' + $item[0] + '.git'), $directory) (Join-Path $root ('clone-' + $item[0])))
        $actual = Tool 'git' @('-C', $directory, 'rev-parse', 'HEAD') (Join-Path $root ($item[0] + '-revision'))
        Require ($actual -ceq $item[1]) 'The official OpenCV 5.1.0 tag commit drifted.'
    }
    $mlas = [IO.File]::ReadAllText((Join-Path $sourceRoot 'opencv-5.1.0/3rdparty/mlas/CMakeLists.txt'))
    Require ($mlas.Contains('MSVC_CXX_ARCHITECTURE_ID') -and $mlas.Contains('Windows kernels are only available for MSVC ARM64')) 'The upstream 5.1 MSVC target normalization is missing; do not apply the historical 5.0 MLAS patch.'
    $matrix = Get-Content -LiteralPath (Join-Path $repo 'packaging/runtime/runtime-package-matrix.json') -Raw | ConvertFrom-Json
    $profileSpec = @($matrix.profiles | Where-Object name -CEQ $Profile)[0]
    $installRoot = Join-Path $work 'install'
    $buildArgs = @('-NoProfile', '-File', (Join-Path $repo 'scripts/Build-OpenCV.ps1'), '-WorkspaceRoot', $work, '-OpenCvSourceRoot', $sourceRoot,
        '-OpenCvInstallRoot', $installRoot, '-OpenCvVersion', '5.1.0', '-Rid', 'win-x64', '-BuildList', $profileSpec.buildList, ('-ExtraCMakeArgs:' + $contract.extraCMakeArgs))
    $plan = Tool 'pwsh' ($buildArgs + '-DescribeOnly') (Join-Path $root 'build-plan') | ConvertFrom-Json
    Require ($plan.Generator -ceq 'Visual Studio 18 2026' -and $plan.Platform -ceq 'x64' -and $plan.BuildList -ceq $profileSpec.buildList) 'The native X64 build plan drifted.'
    # -G suppresses CMake's generator environment defaults. Initialize both fresh
    # build trees with an explicit -T, then reuse the existing build scripts.
    [void](Tool 'cmake' ($plan.CMakeArgs + @('-T', 'host=x64')) (Join-Path $root 'opencv-toolset-configure') $repo 600)
    Native-CMake $plan.BuildDir 'opencv'
    [void](Tool 'pwsh' ($buildArgs + '-Build') (Join-Path $root 'opencv-build') $repo 4200)
    Native-CMake $plan.BuildDir 'opencv'
    if ($Profile -ceq 'full') {
        $upstreamCache = [IO.File]::ReadAllText((Join-Path $plan.BuildDir 'CMakeCache.txt'))
        Require ($upstreamCache -match '(?m)^OPENCV_DNN_MLAS_ENABLED:INTERNAL=0\r?$' -and
            $upstreamCache -match '(?m)^OPENCV_DNN_MLAS_SKIP_REASON:INTERNAL=Windows kernels are only available for MSVC ARM64\r?$') 'Expected the official 5.1 MSVC x64 MLAS boundary.'
    }
    $configs = @($plan.ExpectedOpenCvConfigCMake | Where-Object { Test-Path -LiteralPath $_ })
    Require ($configs.Count -ge 1) 'OpenCV did not install its CMake config.'
    $bins = @($plan.ExpectedRuntimeDirs | Where-Object { Test-Path -LiteralPath $_ })
    Require ($bins.Count -ge 1) 'OpenCV did not install native runtime DLLs.'
    $runtime = $bins[0]
    $wrapper = Join-Path $work 'native'
    [void](Tool 'cmake' @('-S', (Join-Path $repo 'src/OpenCvSharp.Native'), '-B', $wrapper, '-G', 'Visual Studio 18 2026', '-A', 'x64', '-T', 'host=x64',
        "-DOPENCV_CSHARP_RUNTIME_PROFILE=$Profile", "-DOPENCV_CSHARP_OPENCV_BUILD_LIST=$($profileSpec.buildList)",
        "-DOPENCV_CSHARP_OPENCV_DIR=$([IO.Path]::GetDirectoryName($configs[0]))") (Join-Path $root 'wrapper-toolset-configure') $repo 180)
    Native-CMake $wrapper 'wrapper'
    [void](Tool 'pwsh' @('-NoProfile', '-File', (Join-Path $repo 'scripts/Build-Native.ps1'), '-OpenCvDir', ([IO.Path]::GetDirectoryName($configs[0])),
        '-BuildDir', $wrapper, '-Generator', 'Visual Studio 18 2026', '-Platform', 'x64', '-RuntimeProfile', $Profile) (Join-Path $root 'wrapper-build') $repo 1200)
    Require (Native-Ctest ([IO.File]::ReadAllText((Join-Path $root 'wrapper-build.stdout.log')))) 'Three actual native CTest executions are required.'
    Native-CMake $wrapper 'wrapper'
    $native = Join-Path $wrapper 'Release'
    # The wrapper's post-build step copies OpenCV DLLs beside the loader for
    # CTest. Audit that complete closure once and bind it to the installed DLLs.
    foreach ($module in $profileSpec.modules) {
        $name = "opencv_$($module)510.dll"
        Require ((Hash (Join-Path $native $name)) -ceq (Hash (Join-Path $runtime $name))) 'The wrapper copied different OpenCV runtime bytes.'
    }
    [void](Tool 'pwsh' @('-NoProfile', '-File', (Join-Path $repo 'scripts/Test-WindowsRuntimePeClosure.ps1'), '-RuntimeDirectory', $native,
        '-Rid', 'win-x64', '-RuntimeProfile', $Profile, '-OpenCvVersion', '5.1.0', '-DumpbinPath', $hostRecord.dumpbin) (Join-Path $root 'pe-audit'))
    $feed = Join-Path $root 'packages'; [IO.Directory]::CreateDirectory($feed) | Out-Null
    [void](Tool 'pwsh' @('-NoProfile', '-File', (Join-Path $repo 'scripts/Pack-Managed.ps1'), '-PackageVersion', '5.1.0.0', '-OpenCvVersion', '5.1.0',
        '-PackageRevision', '0', '-OutputDir', $feed, '-BuildOutputRoot', (Join-Path $work 'managed-build'), '-RestorePackagesPath', (Join-Path $work 'managed-cache')) (Join-Path $root 'managed-pack') $repo 900)
    [void](Tool 'pwsh' @('-NoProfile', '-File', (Join-Path $repo 'scripts/Pack-Runtime.ps1'), '-Rid', 'win-x64', '-RuntimeProfile', $Profile,
        '-PackageVersion', '5.1.0.0', '-OpenCvVersion', '5.1.0', '-PackageRevision', '0', '-OutputDir', $feed, '-StageRuntime',
        '-StageOutputRoot', (Join-Path $work 'stage'), '-OpenCvNativeRuntimeDir', $native, '-OpenCvRuntimeDir', $runtime,
        '-OpenCvSourceDir', (Join-Path $sourceRoot 'opencv-5.1.0'), '-OpenCvInstallDir', $plan.InstallRoot) (Join-Path $root 'runtime-pack') $repo 600)
    $runtimePackage = @(Get-ChildItem -LiteralPath $feed -Filter 'JYPPX.OpenCV.runtime.win-x64*.nupkg' -File)
    Require ($runtimePackage.Count -eq 1) 'Exactly one current X64 runtime package is required.'
    $expanded = Join-Path $work 'package-expanded'
    [IO.Compression.ZipFile]::ExtractToDirectory($runtimePackage[0].FullName, $expanded)
    $nativeFiles = @(Manifest (Join-Path $expanded 'runtimes/win-x64/native'))
    Require ($nativeFiles.Count -eq ($profileSpec.modules.Count + 1)) 'The packaged native module set drifted.'
    foreach ($file in $nativeFiles) { Require ((Pe-Machine (Join-Path $expanded ('runtimes/win-x64/native/' + $file.path))) -eq 0x8664) 'The package contains a foreign PE architecture.' }
    foreach ($file in @('CMakeCache.txt', 'CMakeFiles/CMakeConfigureLog.yaml')) { $path = Join-Path $plan.BuildDir $file; if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination (Join-Path $root ([IO.Path]::GetFileName($file))) } }
    Save (Join-Path $root 'producer.json') ([ordered]@{ schemaVersion = 1; status = 'verified-hosted-preview-only'; profile = $Profile; rid = 'win-x64'; sourceCommit = $commit;
        runId = $env:GITHUB_RUN_ID; upstream = $contract.upstream; contribUsed = ($Profile -ceq 'full'); legacyMlasPatchApplied = $false;
        nativeArchitecture = 'X64'; ctestPassed = 3; modules = @($profileSpec.modules); abiFunctions = $(if ($Profile -ceq 'full') { 2669 } else { 527 });
        packages = @(Manifest $feed); nativeFiles = $nativeFiles; publicationAllowed = $false; activeIdentityPromoted = $false })
    Write-Host "WINDOWS_X64_51_PRODUCER_OK profile=$Profile modules=$($profileSpec.modules.Count) ctest=3 machine=X64 publication=false"
} else {
    $producerRoot = (Resolve-Path -LiteralPath $InputRoot).Path
    $producer = Get-Content -LiteralPath (Join-Path $producerRoot 'producer.json') -Raw | ConvertFrom-Json
    $producerInputs = Get-Content -LiteralPath (Join-Path $producerRoot 'inputs.json') -Raw | ConvertFrom-Json
    Require ($producer.status -ceq 'verified-hosted-preview-only' -and $producer.profile -ceq $Profile -and $producer.sourceCommit -ceq $commit -and
        $producer.runId -ceq $env:GITHUB_RUN_ID -and -not $producer.publicationAllowed -and -not $producer.activeIdentityPromoted -and
        ($producerInputs.sourceInputs | ConvertTo-Json -Depth 8 -Compress) -ceq ($sourceInputs | ConvertTo-Json -Depth 8 -Compress)) 'The same-run producer source/profile identity drifted.'
    $feed = Join-Path $producerRoot 'packages'
    foreach ($file in $producer.packages) { $path = Join-Path $feed $file.path; Require ((Get-Item -LiteralPath $path).Length -eq $file.bytes -and (Hash $path) -ceq $file.sha256) 'The downloaded producer package bytes drifted.' }
    $runtimeId = 'JYPPX.OpenCV.runtime.win-x64' + $(if ($Profile -ceq 'mini') { '.mini' } else { '' })
    $records = @()
    foreach ($mode in @('net8.0', 'net10.0', 'aot')) {
        $aot = $mode -ceq 'aot'; $tfm = if ($aot) { 'net10.0' } else { $mode }
        $directory = Join-Path $root $mode; [IO.Directory]::CreateDirectory($directory) | Out-Null
        $project = Join-Path $work $mode; [IO.Directory]::CreateDirectory($project) | Out-Null
        $env:NUGET_PACKAGES = Join-Path $project 'nuget'
        $template = [IO.File]::ReadAllText((Join-Path $repo 'tools/HostedWindowsX64PackageSmoke/consumer.csproj.in')).Replace('__TFM__', $tfm).Replace('__AOT__', $aot.ToString().ToLowerInvariant()).Replace('__RUNTIME_PACKAGE__', $runtimeId)
        [IO.File]::WriteAllText((Join-Path $project 'Consumer.csproj'), $template)
        Copy-Item -LiteralPath (Join-Path $repo 'tools/HostedWindowsX64PackageSmoke/Program.cs') -Destination (Join-Path $project 'Program.cs')
        Save (Join-Path $project 'global.json') @{ sdk = @{ version = $(if ($tfm -ceq 'net8.0') { $contract.net8SdkVersion } else { $contract.sdkVersion }); rollForward = 'disable' } }
        $escapedFeed = [Security.SecurityElement]::Escape($feed)
        [IO.File]::WriteAllText((Join-Path $project 'NuGet.Config'), "<configuration><packageSources><clear/><add key=`"local`" value=`"$escapedFeed`"/><add key=`"nuget`" value=`"https://api.nuget.org/v3/index.json`"/></packageSources><packageSourceMapping><packageSource key=`"local`"><package pattern=`"JYPPX.*`"/></packageSource><packageSource key=`"nuget`"><package pattern=`"Microsoft.*`"/><package pattern=`"runtime.*`"/><package pattern=`"System.*`"/></packageSource></packageSourceMapping></configuration>")
        $sdkVersion = Tool 'dotnet' @('--version') (Join-Path $directory 'sdk-version') $project
        Require ($sdkVersion -ceq $(if ($tfm -ceq 'net8.0') { $contract.net8SdkVersion } else { $contract.sdkVersion })) 'The actual consumer SDK differs from its pinned version.'
        [void](Tool 'dotnet' @('restore', 'Consumer.csproj', '--configfile', 'NuGet.Config', '--no-cache') (Join-Path $directory 'restore') $project)
        $assets = Get-Content -LiteralPath (Join-Path $project 'obj/project.assets.json') -Raw | ConvertFrom-Json
        if ($aot) { foreach ($id in @('Microsoft.DotNet.ILCompiler', 'runtime.win-x64.Microsoft.DotNet.ILCompiler', 'Microsoft.NET.ILLink.Tasks')) { Require ($null -ne $assets.libraries.PSObject.Properties["$id/10.0.15"]) 'The actual AOT compiler/linker version drifted.' } }
        $publish = Join-Path $directory 'publish'
        [void](Tool 'dotnet' @('publish', 'Consumer.csproj', '-c', 'Release', '--no-restore', '-o', $publish) (Join-Path $directory 'publish') $project)
        foreach ($name in @('restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log')) { Require ([IO.File]::ReadAllText((Join-Path $directory $name)) -notmatch '(?im)\bwarning\b|\bIL[23]\d{3}\b|\bNU\d{4}\b') 'Unreviewed package consumer restore/publish warning.' }
        $native = @(Get-ChildItem -LiteralPath $publish -File -Filter '*.dll' | Where-Object { $_.Name -match '^opencv_|^JYPPX\.OpenCV\.Native\.dll$' })
        Require ($native.Count -eq $producer.nativeFiles.Count) 'Consumer native payload count drifted.'
        foreach ($file in $producer.nativeFiles) { $path = Join-Path $publish $file.path; Require ((Get-Item -LiteralPath $path).Length -eq $file.bytes -and (Hash $path) -ceq $file.sha256 -and (Pe-Machine $path) -eq 0x8664) 'Consumer native payload bytes/architecture differ from the original package.' }
        $executable = Join-Path $publish 'HostedWindowsX64Consumer.exe'
        Require ((Pe-Machine $executable) -eq 0x8664) 'The actual consumer executable is not X64.'
        if ($aot) { Require (@(Get-ChildItem -LiteralPath $publish -Filter '*.dll' -File | Where-Object { $_.Name -notmatch '^opencv_|^JYPPX\.OpenCV\.Native\.dll$' }).Count -eq 0) 'NativeAOT unexpectedly published managed DLLs.' }
        $results = Join-Path $directory 'results'; [IO.Directory]::CreateDirectory($results) | Out-Null
        $stdout = Tool $executable @($Profile, $results, $(if ($aot) { 'aot' } else { 'managed' })) (Join-Path $directory 'execute') $publish 120
        Require ($stdout.EndsWith('HOSTED_WINDOWS_X64_51_SMOKE_OK')) 'The actual X64 package consumer did not finish its native smoke.'
        $executionErrors = [IO.File]::ReadAllText((Join-Path $directory 'execute.stderr.log'))
        $errorLines = @($executionErrors -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        Require (($Profile -ceq 'mini' -and $errorLines.Count -eq 0) -or ($Profile -ceq 'full' -and $errorLines.Count -le 1 -and
            @($errorLines | Where-Object { $_ -notmatch '^\[ WARN:.*\] global .*net.*setPreferableTarget.*(not supported|not implemented|does not support|ignored)' }).Count -eq 0)) 'Unexpected native consumer stderr.'
        $cache = @(Get-ChildItem -LiteralPath $env:NUGET_PACKAGES -Recurse -File -Filter '*.nupkg' | ForEach-Object { File-Record $_.FullName $env:NUGET_PACKAGES })
        foreach ($file in $producer.packages) { $cacheMatches = @($cache | Where-Object { [IO.Path]::GetFileName($_.path) -ieq $file.path }); Require ($cacheMatches.Count -eq 1 -and $cacheMatches[0].sha256 -ceq $file.sha256) 'The consumer restored different package bytes.' }
        Copy-Item -LiteralPath (Join-Path $project 'Consumer.csproj'), (Join-Path $project 'NuGet.Config'), (Join-Path $project 'global.json'), (Join-Path $project 'obj/project.assets.json') -Destination $directory
        $record = [ordered]@{ schemaVersion = 1; status = 'verified-hosted-preview-only'; profile = $Profile; rid = 'win-x64'; sourceCommit = $commit; runId = $env:GITHUB_RUN_ID;
            targetFramework = $tfm; mode = $mode; sdkVersion = $sdkVersion; publishAot = $aot; publishTrimmed = $aot; publishSingleFile = $aot; selfContained = $aot; trimMode = 'partial'; warningCount = 0;
            nativeFiles = $producer.nativeFiles; publishedFiles = @(Manifest $publish); packageArchives = $cache; results = @(Manifest $results);
            stdout = File-Record (Join-Path $directory 'execute.stdout.log') $root; stderr = File-Record (Join-Path $directory 'execute.stderr.log') $root;
            publicationAllowed = $false; activeIdentityPromoted = $false; exitCode = 0 }
        Save (Join-Path $directory 'consumer.json') $record
        $records += $record
        Write-Host "WINDOWS_X64_51_CONSUMER_OK profile=$Profile mode=$mode native_files=$($native.Count) warnings=0"
    }
    Save (Join-Path $root 'execution.json') ([ordered]@{ schemaVersion = 1; status = 'verified-hosted-preview-only'; profile = $Profile; rid = 'win-x64'; sourceCommit = $commit; runId = $env:GITHUB_RUN_ID;
        nativeManagedExecutions = 2; nativeAotPublishes = 1; nativeAotExecutions = 1; producerManifest = File-Record (Join-Path $producerRoot 'producer.json') $producerRoot;
        publicationAllowed = $false; activeIdentityPromoted = $false })
    Write-Host "WINDOWS_X64_51_COMPLETE profile=$Profile managed=2 aot=1 publication=false"
}
