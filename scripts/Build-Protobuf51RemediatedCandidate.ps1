[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$WorkspaceRoot,
    [Parameter(Mandatory)][string]$OpenCvSourceRoot,
    [Parameter(Mandatory)][string]$PythonExecutable,
    [ValidateRange(1, 4)][int]$Parallel = 2,
    [string]$EigenIncludePath = '/usr/include/eigen3',
    [string]$VisualStudioInstall = 'C:\Program Files\Microsoft Visual Studio\18\Community',
    [switch]$ResumeAfterUpstreamBuild
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$work = (Resolve-Path -LiteralPath $WorkspaceRoot).Path
$sources = (Resolve-Path -LiteralPath $OpenCvSourceRoot).Path
$opencv = Join-Path $sources 'opencv-5.1.0'
$contrib = Join-Path $sources 'opencv_contrib-5.1.0'
$output = Join-Path $work 'security-output'
if ((Test-Path -LiteralPath $output) -and -not $ResumeAfterUpstreamBuild) { throw 'A fresh output directory is required; completed and failed build evidence must be preserved.' }
if ($ResumeAfterUpstreamBuild -and (-not (Test-Path -LiteralPath (Join-Path $output 'steps.json')) -or (Test-Path -LiteralPath (Join-Path $output 'build.json')))) { throw 'Resume requires an unfinished build with retained steps.' }
if (-not $IsWindows -and (-not $IsLinux -or (& uname -m) -cne 'x86_64')) { throw 'This candidate builder requires native Windows/Linux x64.' }
foreach ($row in @(@($opencv, 'e4f78fbcf1a773fbed69e14500e8b734963eb585'), @($contrib, 'b67a855188a3d683813731010f6d39ac614733a4'))) {
    $head = & git -C $row[0] rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $head -cne $row[1]) { throw 'The reviewed official upstream source revision is required.' }
    if (-not $ResumeAfterUpstreamBuild) {
        & git -C $row[0] diff --quiet
        if ($LASTEXITCODE -ne 0) { throw 'The candidate source checkout must start clean.' }
    }
}
[void][IO.Directory]::CreateDirectory($output)
$env:CMAKE_BUILD_PARALLEL_LEVEL = [string]$Parallel
$steps = [Collections.Generic.List[object]]::new()
function FileRow([string]$Path, [string]$Name = '') {
    if (-not $Name) { $Name = [IO.Path]::GetRelativePath($work, $Path).Replace('\', '/') }
    [ordered]@{ path = $Name; bytes = (Get-Item -LiteralPath $Path).Length; sha256 = (Get-FileHash -LiteralPath $Path).Hash.ToLowerInvariant() }
}
function JsonFile([string]$Path, [object]$Value) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 30) + "`n", [Text.UTF8Encoding]::new($false))
}
function Tool([string]$Name, [string]$Executable, [string[]]$Arguments) {
    if (@($steps | Where-Object name -CEQ $Name).Count) { throw "Refusing to overwrite retained step: $Name" }
    Write-Host "PROTOBUF_51_REBUILD_STEP name=$Name state=running"
    $prefix = Join-Path $output $Name
    $watch = [Diagnostics.Stopwatch]::StartNew()
    & $Executable @Arguments 1> "$prefix.stdout.log" 2> "$prefix.stderr.log"
    $code = $LASTEXITCODE
    $steps.Add([ordered]@{ name = $Name; command = @($Executable) + $Arguments; exitCode = $code; seconds = $watch.Elapsed.TotalSeconds;
        stdout = FileRow "$prefix.stdout.log"; stderr = FileRow "$prefix.stderr.log" })
    JsonFile (Join-Path $output 'steps.json') @($steps.ToArray())
    if ($code -ne 0) { Get-Content "$prefix.stdout.log" -Tail 12; Get-Content "$prefix.stderr.log" -Tail 12; throw "Candidate rebuild failed at $Name, exit=$code." }
    Write-Host "PROTOBUF_51_REBUILD_STEP name=$Name state=passed"
}
$implementation = @('Directory.Build.props', 'scripts/Build-Protobuf51RemediatedCandidate.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1',
    'scripts/Build-OpenCV.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Invoke-ProtobufMessageSetProbe.py', 'tools/ProtobufMessageSetProbe/Program.cpp',
    'scripts/Audit-Linux51Runtime.py', 'packaging/runtime/runtime-package-matrix.json', 'packaging/runtime/runtime-generic-linux-preview-matrix.json',
    'packaging/runtime/patches/opencv-5.1.0-photo-ccm-instance-color-space.patch', 'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch')
$implementation += @(Get-ChildItem -LiteralPath (Join-Path $repo 'src/OpenCvSharp.Native') -Recurse -File | ForEach-Object { [IO.Path]::GetRelativePath($repo, $_.FullName).Replace('\', '/') })
$implementation = @($implementation | Sort-Object -Unique -CaseSensitive)
$continuation = $null
if ($ResumeAfterUpstreamBuild) {
    $prior = @(Get-Content -LiteralPath (Join-Path $output 'steps.json') -Raw | ConvertFrom-Json)
    $expectedSteps = if ($IsWindows) { 'security-patch|build-plan|toolset-configure|opencv-build' } else { 'security-patch|build-plan|opencv-build' }
    if (($prior.name -join '|') -cne $expectedSteps -or @($prior | Where-Object exitCode -NE 0).Count) { throw 'Only a successful, unchanged upstream build can be resumed.' }
    foreach ($step in $prior) {
        foreach ($field in @('stdout', 'stderr')) {
            $actual = FileRow (Join-Path $work $step.$field.path)
            if ($actual.sha256 -cne $step.$field.sha256 -or $actual.bytes -ne $step.$field.bytes) { throw 'Retained upstream logs drifted.' }
        }
        $steps.Add($step)
    }
    $inputRows = @(Get-Content -LiteralPath (Join-Path $output 'executed-inputs.json') -Raw | ConvertFrom-Json)
    if (($inputRows.path -join '|') -cne ($implementation -join '|')) { throw 'Original build input closure changed.' }
    foreach ($input in $inputRows | Where-Object path -CNE 'scripts/Build-Protobuf51RemediatedCandidate.ps1') {
        $actual = FileRow (Join-Path $repo $input.path)
        if ($actual.sha256 -cne $input.sha256 -or $actual.bytes -ne $input.bytes) { throw "Original build input changed: $($input.path)" }
    }
    Copy-Item -LiteralPath (Join-Path $output 'steps.json') -Destination (Join-Path $output 'steps.before-continuation.json') -ErrorAction Stop
    $continuationPath = 'scripts/Build-Protobuf51RemediatedCandidate.ps1'
    $zip = [IO.Compression.ZipFile]::Open((Join-Path $output 'continuation-inputs.zip'), [IO.Compression.ZipArchiveMode]::Create)
    try { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $repo $continuationPath), $continuationPath) }
    finally { $zip.Dispose() }
    $continuation = [ordered]@{ reason = 'Resume after installed CMake configuration selection failed; successful upstream compilation was not repeated.';
        inputs = @(FileRow (Join-Path $repo $continuationPath) $continuationPath); archive = FileRow (Join-Path $output 'continuation-inputs.zip');
        priorSteps = FileRow (Join-Path $output 'steps.before-continuation.json'); resumeAfterUpstreamBuild = $true }
    JsonFile (Join-Path $output 'continuation.json') $continuation
} else {
    $zip = [IO.Compression.ZipFile]::Open((Join-Path $output 'executed-inputs.zip'), [IO.Compression.ZipArchiveMode]::Create)
    try { foreach ($path in $implementation) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $repo $path), $path) } }
    finally { $zip.Dispose() }
    $inputRows = @($implementation | ForEach-Object { FileRow (Join-Path $repo $_) $_ })
    JsonFile (Join-Path $output 'executed-inputs.json') $inputRows
    Tool 'security-patch' 'pwsh' @('-NoProfile', '-File', (Join-Path $repo 'scripts/Apply-Protobuf51SecurityPatch.ps1'), '-OpenCvSourceDir', $opencv)
}
$patch = (Get-Content (Join-Path $output 'security-patch.stdout.log') | Where-Object { $_.StartsWith('{') } | Select-Object -First 1) | ConvertFrom-Json
$windows = $IsWindows
$rid = if ($windows) { 'win-x64' } else { 'ubuntu.22.04-x64' }
$generator = if ($windows) { 'Visual Studio 18 2026' } else { 'Ninja' }
$matrix = Get-Content (Join-Path $repo 'packaging/runtime/runtime-package-matrix.json') -Raw | ConvertFrom-Json
$full = @($matrix.profiles | Where-Object name -CEQ 'full')[0]
$arguments = @('-NoProfile', '-File', (Join-Path $repo 'scripts/Build-OpenCV.ps1'), '-WorkspaceRoot', $work, '-OpenCvSourceRoot', $sources,
    '-OpenCvInstallRoot', (Join-Path $work 'install'), '-OpenCvRuntimeVersionSuffix', '5.1.0-protobuf-security', '-OpenCvVersion', '5.1.0',
    '-Rid', $rid, '-Generator', $generator, '-BuildList', $full.buildList)
if ($windows) {
    $contract = Get-Content (Join-Path $repo 'packaging/runtime/runtime-windows-x64-51-preview.json') -Raw | ConvertFrom-Json
    $arguments += @('-Platform', 'x64', ('-ExtraCMakeArgs:' + $contract.extraCMakeArgs))
} else { $arguments += @('-GenericLinuxPreview', '-EigenIncludePath', $EigenIncludePath) }
if (-not $ResumeAfterUpstreamBuild) { Tool 'build-plan' 'pwsh' ($arguments + '-DescribeOnly') }
$plan = Get-Content (Join-Path $output 'build-plan.stdout.log') -Raw | ConvertFrom-Json
if (-not $ResumeAfterUpstreamBuild) {
    if (Test-Path -LiteralPath $plan.BuildDir) { throw 'Refusing to reuse an existing native build directory.' }
    if ($windows) { Tool 'toolset-configure' 'cmake' ($plan.CMakeArgs + @('-T', 'host=x64')) }
    Tool 'opencv-build' 'pwsh' ($arguments + '-Build')
}
$configs = @($plan.ExpectedOpenCvConfigCMake | Where-Object { Test-Path -LiteralPath $_ })
$installPrefix = [IO.Path]::GetFullPath($plan.InstallRoot).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
$configs = @($configs | Where-Object { [IO.Path]::GetFullPath($_).StartsWith($installPrefix, [StringComparison]::OrdinalIgnoreCase) })
# Windows installs a forwarding config as well as the architecture-specific config.
if ($windows) { $configs = @($configs | Where-Object { $_ -match '[\\/]x64[\\/]vc\d+[\\/]lib[\\/]OpenCVConfig\.cmake$' }) }
if ($configs.Count -ne 1) { throw 'Exactly one installed architecture-specific OpenCV configuration is required.' }
$config = [IO.Path]::GetDirectoryName($configs[0])
Copy-Item -LiteralPath (Join-Path $plan.BuildDir 'CMakeCache.txt') -Destination (Join-Path $output 'opencv-CMakeCache.txt')
$runtime = if ($windows) { @(Get-ChildItem -LiteralPath $plan.InstallRoot -Recurse -File -Filter 'opencv_core510.dll')[0].DirectoryName } else { Join-Path $plan.InstallRoot 'lib' }
$profiles = @()
foreach ($profile in $matrix.profiles) {
    $name = [string]$profile.name
    $wrapper = Join-Path $work "wrapper-$name"
    $cmake = @('-S', (Join-Path $repo 'src/OpenCvSharp.Native'), '-B', $wrapper, '-G', $generator,
        '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_EXPORT_COMPILE_COMMANDS=ON', "-DOPENCV_CSHARP_RUNTIME_PROFILE=$name",
        "-DOPENCV_CSHARP_OPENCV_BUILD_LIST=$($profile.buildList)", "-DOPENCV_CSHARP_OPENCV_DIR=$config")
    if ($windows) { $cmake += @('-A', 'x64', '-T', 'host=x64') }
    Tool "$name-configure" 'cmake' $cmake
    Tool "$name-build" 'cmake' @('--build', $wrapper, '--config', 'Release')
    Tool "$name-ctest" 'ctest' @('--test-dir', $wrapper, '-C', 'Release', '--output-on-failure')
    if ([IO.File]::ReadAllText((Join-Path $output "$name-ctest.stdout.log")) -notmatch '100% tests passed, 0 tests failed out of 3') { throw 'All three native tests are required.' }
    Copy-Item -LiteralPath (Join-Path $wrapper 'CMakeCache.txt') -Destination (Join-Path $output "$name-CMakeCache.txt")
    $stage = Join-Path $output "$name-runtime"
    [void][IO.Directory]::CreateDirectory($stage)
    $loader = if ($windows) { Join-Path $wrapper 'Release/JYPPX.OpenCV.Native.dll' } else { Join-Path $wrapper 'libJYPPX.OpenCV.Native.so' }
    Copy-Item -LiteralPath $loader -Destination $stage
    foreach ($module in $profile.modules) {
        if ($windows) { Copy-Item -LiteralPath (Join-Path $runtime "opencv_${module}510.dll") -Destination $stage }
        else { foreach ($suffix in @('', '.501', '.5.1.0')) { Copy-Item -LiteralPath (Join-Path $runtime "libopencv_$module.so$suffix") -Destination $stage } }
    }
    if (-not $windows) { Tool "$name-elf-audit" $PythonExecutable @((Join-Path $repo 'scripts/Audit-Linux51Runtime.py'), '--directory', $stage, '--profile', $name, '--output', (Join-Path $output "$name-elf.json")) }
    $profiles += [ordered]@{ profile = $name; upstreamBuildProfile = 'full'; separateMinimalUpstreamBuild = $false; modules = @($profile.modules);
        files = @(Get-ChildItem -LiteralPath $stage -File | Sort-Object Name | ForEach-Object { FileRow $_.FullName }); ctestPassed = 3 }
}
$libraryName = if ($windows) { 'libprotobuf.lib' } else { 'liblibprotobuf.a' }
$libraries = @(Get-ChildItem -LiteralPath (Join-Path $plan.BuildDir '3rdparty') -Recurse -File -Filter $libraryName)
if ($libraries.Count -ne 1) { throw 'One actual compiled Protobuf archive is required.' }
$compilerFiles = @(Get-ChildItem -LiteralPath (Join-Path $plan.BuildDir 'CMakeFiles') -Recurse -File -Filter 'CMakeCXXCompiler.cmake')
$compilerText = [IO.File]::ReadAllText($compilerFiles[0].FullName)
if ($compilerText -notmatch 'set\(CMAKE_CXX_COMPILER "([^"]+)"\)') { throw 'Actual C++ compiler was not recorded.' }
$compiler = $Matches[1]
$probeArgs = @((Join-Path $repo 'scripts/Invoke-ProtobufMessageSetProbe.py'), '--include', (Join-Path $opencv '3rdparty/protobuf/src'),
    '--library', $libraries[0].FullName, '--compiler', $compiler, '--output', (Join-Path $output 'protobuf-probe'), '--expected', 'fixed')
if ($windows) { $probeArgs += @('--vs-install', $VisualStudioInstall) }
Tool 'protobuf-probe' $PythonExecutable $probeArgs
Tool 'security-patch-final' 'pwsh' @('-NoProfile', '-File', (Join-Path $repo 'scripts/Apply-Protobuf51SecurityPatch.ps1'), '-OpenCvSourceDir', $opencv, '-CheckOnly')
$modified = @(& git -C $opencv diff --name-only | Sort-Object -CaseSensitive)
$expectedModified = @($patch.Targets.Path) + 'modules/photo/src/ccm/ccm.cpp' | Sort-Object -CaseSensitive
if (($modified -join '|') -cne ($expectedModified -join '|')) { throw 'Unexpected modified upstream sources.' }
& git -C $contrib diff --quiet
if ($LASTEXITCODE -ne 0) { throw 'Contrib source changed during compilation.' }
$receipt = [ordered]@{ schemaVersion = 1; status = 'verified-local-security-rebuild'; openCvVersion = '5.1.0'; rid = $rid;
    baseCommit = (& git -C $repo rev-parse HEAD); worktreeChangesIncluded = $true; execution = 'local'; upstreamCommit = 'e4f78fbcf1a773fbed69e14500e8b734963eb585';
    contribCommit = 'b67a855188a3d683813731010f6d39ac614733a4'; sourcePatches = @($patch); modifiedOpenCvFiles = $modified;
    buildPlan = $plan; compiledProtobufLibrary = FileRow $libraries[0].FullName; profiles = $profiles; steps = @($steps.ToArray());
    executedInputs = $inputRows; executedInputArchive = FileRow (Join-Path $output 'executed-inputs.zip'); continuation = $continuation;
    limits = [ordered]@{ publicationAllowed = $false; hostedValidated = $false; activeIdentityPromoted = $false; completeVulnerabilityReview = $false;
        packageConsumersValidated = $false; originalCandidatesModified = $false; onnxExploitabilityDemonstrated = $false } }
JsonFile (Join-Path $output 'build.json') $receipt
Write-Host "PROTOBUF_51_SECURITY_REBUILD_OK rid=$rid profiles=2 ctest=6 protobuf_fixed_cases=18 output=$output"
