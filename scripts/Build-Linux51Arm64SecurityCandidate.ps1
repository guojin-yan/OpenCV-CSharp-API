[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$WorkspaceRoot,
    [Parameter(Mandatory)][string]$OpenCvSourceRoot,
    [Parameter(Mandatory)][string]$PythonExecutable,
    [ValidateRange(1, 4)][int]$Parallel = 2
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsLinux -or (& uname -m) -cne 'aarch64') { throw 'Native Linux ARM64 is required.' }
$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$work = (Resolve-Path -LiteralPath $WorkspaceRoot).Path
$sources = (Resolve-Path -LiteralPath $OpenCvSourceRoot).Path
$opencv = Join-Path $sources 'opencv-5.1.0'
$contrib = Join-Path $sources 'opencv_contrib-5.1.0'
$output = Join-Path $work 'security-output'
if (Test-Path -LiteralPath $output) { throw 'A fresh build directory is required; preserve failed and completed evidence.' }
foreach ($row in @(@($opencv, 'e4f78fbcf1a773fbed69e14500e8b734963eb585'), @($contrib, 'b67a855188a3d683813731010f6d39ac614733a4'))) {
    $head = & git -C $row[0] rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $head -cne $row[1]) { throw 'Exact official 5.1.0 commits required.' }
    & git -C $row[0] diff --quiet
    if ($LASTEXITCODE -ne 0) { throw 'Upstream source must start clean.' }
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
    if (@($steps | Where-Object name -CEQ $Name).Count) { throw "Duplicate retained build step: $Name" }
    Write-Host "ARM64_SECURITY_REBUILD_STEP name=$Name state=running"
    $prefix = Join-Path $output $Name
    $watch = [Diagnostics.Stopwatch]::StartNew()
    & $Executable @Arguments 1> "$prefix.stdout.log" 2> "$prefix.stderr.log"
    $code = $LASTEXITCODE
    $steps.Add([ordered]@{ name = $Name; command = @($Executable) + $Arguments; exitCode = $code; seconds = $watch.Elapsed.TotalSeconds;
        stdout = FileRow "$prefix.stdout.log"; stderr = FileRow "$prefix.stderr.log" })
    JsonFile (Join-Path $output 'steps.json') @($steps.ToArray())
    if ($code -ne 0) { Get-Content "$prefix.stdout.log" -Tail 12; Get-Content "$prefix.stderr.log" -Tail 12; throw "ARM64 build failed at $Name, exit=$code." }
    Write-Host "ARM64_SECURITY_REBUILD_STEP name=$Name state=passed"
}
$implementation = @('Directory.Build.props', 'scripts/Build-Linux51Arm64SecurityCandidate.ps1', 'scripts/Audit-Linux51Arm64Runtime.py',
    'scripts/Build-OpenCV.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1',
    'scripts/Invoke-ProtobufMessageSetProbe.py', 'tools/ProtobufMessageSetProbe/Program.cpp',
    'packaging/runtime/runtime-package-matrix.json', 'packaging/runtime/runtime-generic-linux-arm64-preview-matrix.json',
    'packaging/runtime/patches/opencv-5.1.0-photo-ccm-instance-color-space.patch', 'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch')
$implementation += @(Get-ChildItem -LiteralPath (Join-Path $repo 'src/OpenCvSharp.Native') -Recurse -File |
    ForEach-Object { [IO.Path]::GetRelativePath($repo, $_.FullName).Replace('\', '/') })
$implementation = @($implementation | Sort-Object -Unique -CaseSensitive)
$zip = [IO.Compression.ZipFile]::Open((Join-Path $output 'executed-inputs.zip'), [IO.Compression.ZipArchiveMode]::Create)
try { foreach ($path in $implementation) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $repo $path), $path) } }
finally { $zip.Dispose() }
$inputRows = @($implementation | ForEach-Object { FileRow (Join-Path $repo $_) $_ })
JsonFile (Join-Path $output 'executed-inputs.json') $inputRows
Tool 'security-patch' 'pwsh' @('-NoProfile', '-File', (Join-Path $repo 'scripts/Apply-Protobuf51SecurityPatch.ps1'), '-OpenCvSourceDir', $opencv)
$patch = (Get-Content (Join-Path $output 'security-patch.stdout.log') | Where-Object { $_.StartsWith('{') } | Select-Object -First 1) | ConvertFrom-Json
$matrix = Get-Content (Join-Path $repo 'packaging/runtime/runtime-generic-linux-arm64-preview-matrix.json') -Raw | ConvertFrom-Json
$full = @($matrix.profiles | Where-Object name -CEQ 'full')[0]
$arguments = @('-NoProfile', '-File', (Join-Path $repo 'scripts/Build-OpenCV.ps1'), '-WorkspaceRoot', $work, '-OpenCvSourceRoot', $sources,
    '-OpenCvInstallRoot', (Join-Path $work 'install'), '-OpenCvRuntimeVersionSuffix', '5.1.0-protobuf-security', '-OpenCvVersion', '5.1.0',
    '-Rid', 'ubuntu.22.04-arm64', '-Generator', 'Ninja', '-BuildList', $full.buildList, '-GenericLinuxPreview', '-EigenIncludePath', '/usr/include/eigen3')
Tool 'build-plan' 'pwsh' ($arguments + '-DescribeOnly')
$plan = Get-Content (Join-Path $output 'build-plan.stdout.log') -Raw | ConvertFrom-Json
if (Test-Path -LiteralPath $plan.BuildDir) { throw 'Refusing to reuse a native build directory.' }
Tool 'opencv-build' 'pwsh' ($arguments + '-Build')
$installPrefix = [IO.Path]::GetFullPath($plan.InstallRoot).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
$configs = @($plan.ExpectedOpenCvConfigCMake | Where-Object { (Test-Path -LiteralPath $_) -and [IO.Path]::GetFullPath($_).StartsWith($installPrefix, [StringComparison]::Ordinal) })
if ($configs.Count -ne 1) { throw 'Exactly one installed OpenCV configuration required.' }
$config = [IO.Path]::GetDirectoryName($configs[0])
$runtime = Join-Path $plan.InstallRoot 'lib'
Copy-Item -LiteralPath (Join-Path $plan.BuildDir 'CMakeCache.txt') -Destination (Join-Path $output 'opencv-CMakeCache.txt')
$profiles = @()
foreach ($profile in $matrix.profiles) {
    $name = [string]$profile.name
    $wrapper = Join-Path $work "wrapper-$name"
    Tool "$name-configure" 'cmake' @('-S', (Join-Path $repo 'src/OpenCvSharp.Native'), '-B', $wrapper, '-G', 'Ninja',
        '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_EXPORT_COMPILE_COMMANDS=ON', "-DOPENCV_CSHARP_RUNTIME_PROFILE=$name",
        "-DOPENCV_CSHARP_OPENCV_BUILD_LIST=$($profile.buildList)", "-DOPENCV_CSHARP_OPENCV_DIR=$config")
    Tool "$name-build" 'cmake' @('--build', $wrapper, '--config', 'Release')
    Tool "$name-ctest" 'ctest' @('--test-dir', $wrapper, '-C', 'Release', '--output-on-failure')
    if ([IO.File]::ReadAllText((Join-Path $output "$name-ctest.stdout.log")) -notmatch '100% tests passed, 0 tests failed out of 3') { throw 'All three native tests required.' }
    Copy-Item -LiteralPath (Join-Path $wrapper 'CMakeCache.txt') -Destination (Join-Path $output "$name-CMakeCache.txt")
    $stage = Join-Path $output "$name-runtime"
    [void][IO.Directory]::CreateDirectory($stage)
    Copy-Item -LiteralPath (Join-Path $wrapper 'libJYPPX.OpenCV.Native.so') -Destination $stage
    foreach ($module in $profile.modules) {
        foreach ($suffix in @('', '.501', '.5.1.0')) { Copy-Item -LiteralPath (Join-Path $runtime "libopencv_$module.so$suffix") -Destination $stage }
    }
    Tool "$name-elf-audit" $PythonExecutable @((Join-Path $repo 'scripts/Audit-Linux51Arm64Runtime.py'), '--directory', $stage, '--profile', $name, '--output', (Join-Path $output "$name-elf.json"))
    $profiles += [ordered]@{ profile = $name; upstreamBuildProfile = 'full'; separateMinimalUpstreamBuild = $false; modules = @($profile.modules);
        files = @(Get-ChildItem -LiteralPath $stage -File | Sort-Object Name | ForEach-Object { FileRow $_.FullName }); ctestPassed = 3 }
}
$libraries = @(Get-ChildItem -LiteralPath (Join-Path $plan.BuildDir '3rdparty') -Recurse -File -Filter 'liblibprotobuf.a')
if ($libraries.Count -ne 1) { throw 'One actual compiled Protobuf archive required.' }
$compilerFiles = @(Get-ChildItem -LiteralPath (Join-Path $plan.BuildDir 'CMakeFiles') -Recurse -File -Filter 'CMakeCXXCompiler.cmake')
if ($compilerFiles.Count -ne 1 -or [IO.File]::ReadAllText($compilerFiles[0].FullName) -notmatch 'set\(CMAKE_CXX_COMPILER "([^"]+)"\)') { throw 'Actual C++ compiler required.' }
$compiler = $Matches[1]
Tool 'protobuf-probe' $PythonExecutable @((Join-Path $repo 'scripts/Invoke-ProtobufMessageSetProbe.py'), '--include', (Join-Path $opencv '3rdparty/protobuf/src'),
    '--library', $libraries[0].FullName, '--compiler', $compiler, '--output', (Join-Path $output 'protobuf-probe'), '--expected', 'fixed')
Tool 'security-patch-final' 'pwsh' @('-NoProfile', '-File', (Join-Path $repo 'scripts/Apply-Protobuf51SecurityPatch.ps1'), '-OpenCvSourceDir', $opencv, '-CheckOnly')
$modified = @(& git -C $opencv diff --name-only | Sort-Object -CaseSensitive)
$expectedModified = @($patch.Targets.Path) + 'modules/photo/src/ccm/ccm.cpp' | Sort-Object -CaseSensitive
if (($modified -join '|') -cne ($expectedModified -join '|')) { throw 'Unexpected modified upstream sources.' }
& git -C $contrib diff --quiet
if ($LASTEXITCODE -ne 0) { throw 'Contrib changed during compilation.' }
JsonFile (Join-Path $output 'build.json') ([ordered]@{ schemaVersion = 1; status = 'verified-local-security-rebuild'; openCvVersion = '5.1.0'; rid = 'ubuntu.22.04-arm64';
    baseCommit = (& git -C $repo rev-parse HEAD); worktreeChangesIncluded = $true; execution = 'local'; upstreamCommit = 'e4f78fbcf1a773fbed69e14500e8b734963eb585';
    contribCommit = 'b67a855188a3d683813731010f6d39ac614733a4'; sourcePatches = @($patch); modifiedOpenCvFiles = $modified;
    buildPlan = $plan; compiledProtobufLibrary = FileRow $libraries[0].FullName; profiles = $profiles; steps = @($steps.ToArray());
    executedInputs = $inputRows; executedInputArchive = FileRow (Join-Path $output 'executed-inputs.zip'); continuation = $null;
    limits = [ordered]@{ publicationAllowed = $false; hostedValidated = $false; activeIdentityPromoted = $false; completeVulnerabilityReview = $false;
        packageConsumersValidated = $false; originalCandidatesModified = $false; onnxExploitabilityDemonstrated = $false } })
Write-Host "ARM64_SECURITY_REBUILD_OK rid=ubuntu.22.04-arm64 profiles=2 ctest=6 fixed_probe_cases=18"
