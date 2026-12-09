[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$WorkspaceRoot,
    [Parameter(Mandatory)][string]$OpenCvSourceRoot,
    [ValidateRange(1,4)][int]$Parallel = 2
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$work = (Resolve-Path -LiteralPath $WorkspaceRoot).Path
$sources = (Resolve-Path -LiteralPath $OpenCvSourceRoot).Path
$opencv = Join-Path $sources 'opencv-5.1.0'
$contrib = Join-Path $sources 'opencv_contrib-5.1.0'
$out = Join-Path $work 'runtime-build'
if (Test-Path -LiteralPath $out) { throw 'Use a fresh workspace; preserve previous build attempts.' }
foreach ($entry in @(@($opencv,'e4f78fbcf1a773fbed69e14500e8b734963eb585'),@($contrib,'b67a855188a3d683813731010f6d39ac614733a4'))) {
    $head = (& git -C $entry[0] rev-parse HEAD).Trim()
    if ($LASTEXITCODE -ne 0 -or $head -cne $entry[1]) { throw 'Exact official 5.1.0 source commits are required.' }
    & git -C $entry[0] diff --quiet
    if ($LASTEXITCODE -ne 0) { throw 'Use clean isolated upstream sources.' }
}
[void][IO.Directory]::CreateDirectory($out)
$env:CMAKE_BUILD_PARALLEL_LEVEL = [string]$Parallel
$steps = [Collections.Generic.List[object]]::new()
function Row([string]$Path, [string]$Name = '') {
    if (-not $Name) { $Name = [IO.Path]::GetRelativePath($work,$Path).Replace('\','/') }
    [ordered]@{ path=$Name; bytes=(Get-Item -LiteralPath $Path).Length; sha256=(Get-FileHash -LiteralPath $Path).Hash.ToLowerInvariant() }
}
function Json([string]$Path, $Value) { [IO.File]::WriteAllText($Path,(($Value|ConvertTo-Json -Depth 24).Replace("`r`n","`n")+"`n"),[Text.UTF8Encoding]::new($false)) }
function Tool([string]$Name,[string]$Program,[string[]]$Arguments) {
    Write-Host "LIBPNG_RUNTIME_STEP_START name=$Name"
    $watch=[Diagnostics.Stopwatch]::StartNew()
    & $Program @Arguments 1> (Join-Path $out "$Name.stdout.log") 2> (Join-Path $out "$Name.stderr.log")
    $code=$LASTEXITCODE; $watch.Stop()
    $steps.Add([ordered]@{name=$Name;program=$Program;arguments=$Arguments;exitCode=$code;elapsedSeconds=$watch.Elapsed.TotalSeconds;
        stdout=Row (Join-Path $out "$Name.stdout.log");stderr=Row (Join-Path $out "$Name.stderr.log")})
    Json (Join-Path $out 'steps.json') @($steps.ToArray())
    if ($code -ne 0) { Get-Content (Join-Path $out "$Name.stdout.log") -Tail 15; Get-Content (Join-Path $out "$Name.stderr.log") -Tail 15; throw "Runtime build failed: $Name (exit=$code)." }
    Write-Host "LIBPNG_RUNTIME_STEP_PASS name=$Name"
}
$inputs = @('Directory.Build.props','scripts/Build-LibPng51Runtime.ps1','scripts/Build-OpenCV.ps1','scripts/Apply-OpenCvSourcePatches.ps1',
    'scripts/Apply-Protobuf51SecurityPatch.ps1','scripts/Apply-LibPng51StreamPatch.ps1','scripts/Audit-Linux51Runtime.py',
    'packaging/runtime/runtime-package-matrix.json','packaging/runtime/runtime-windows-x64-51-preview.json',
    'packaging/runtime/patches/opencv-5.1.0-photo-ccm-instance-color-space.patch',
    'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch','packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch')
$inputs += @(& git -C $repo ls-files src/OpenCvSharp.Native)
$inputs = @($inputs | Sort-Object -Unique -CaseSensitive)
Json (Join-Path $out 'executed-inputs.json') @($inputs | ForEach-Object { Row (Join-Path $repo $_) $_ })
$archive=[IO.Compression.ZipFile]::Open((Join-Path $out 'executed-inputs.zip'),[IO.Compression.ZipArchiveMode]::Create)
try { foreach($name in $inputs){ [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,(Join-Path $repo $name),$name) } }
finally { $archive.Dispose() }
$windows=$IsWindows
$rid=if($windows){'win-x64'}else{'ubuntu.22.04-x64'}
$generator=if($windows){'Visual Studio 18 2026'}else{'Ninja'}
$matrix=Get-Content (Join-Path $repo 'packaging/runtime/runtime-package-matrix.json') -Raw|ConvertFrom-Json
$full=@($matrix.profiles|Where-Object name -CEQ 'full')[0]
$buildArguments=@('-NoProfile','-File',(Join-Path $repo 'scripts/Build-OpenCV.ps1'),'-WorkspaceRoot',$work,'-OpenCvSourceRoot',$sources,
    '-OpenCvInstallRoot',(Join-Path $work 'install'),'-OpenCvRuntimeVersionSuffix','5.1.0-libpng-security','-OpenCvVersion','5.1.0',
    '-Rid',$rid,'-Generator',$generator,'-BuildList',[string]$full.buildList)
if($windows){
    $contract=Get-Content (Join-Path $repo 'packaging/runtime/runtime-windows-x64-51-preview.json') -Raw|ConvertFrom-Json
    $buildArguments+=@('-Platform','x64',('-ExtraCMakeArgs:'+[string]$contract.extraCMakeArgs+' -Thost=x64'))
}else{ $buildArguments+=@('-GenericLinuxPreview','-EigenIncludePath','/usr/include/eigen3') }
Tool 'build-plan' 'pwsh' ($buildArguments+'-DescribeOnly')
$plan=Get-Content (Join-Path $out 'build-plan.stdout.log') -Raw|ConvertFrom-Json
if(Test-Path -LiteralPath $plan.BuildDir){throw 'Refusing to reuse a prior OpenCV build directory.'}
Tool 'opencv-build' 'pwsh' ($buildArguments+'-Build')
$prefix=[IO.Path]::GetFullPath($plan.InstallRoot).TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
$configs=@($plan.ExpectedOpenCvConfigCMake|Where-Object { (Test-Path -LiteralPath $_) -and [IO.Path]::GetFullPath($_).StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) })
if($windows){$configs=@($configs|Where-Object{$_ -match '[\\/]x64[\\/]vc\d+[\\/]lib[\\/]OpenCVConfig\.cmake$'})}
if($configs.Count -ne 1){throw 'One installed architecture-specific OpenCV config is required.'}
$config=[IO.Path]::GetDirectoryName($configs[0])
$runtime=if($windows){@(Get-ChildItem -LiteralPath $plan.InstallRoot -Recurse -File -Filter opencv_core510.dll)[0].DirectoryName}else{Join-Path $plan.InstallRoot 'lib'}
$profiles=@()
foreach($profile in $matrix.profiles){
    $name=[string]$profile.name;$wrapper=Join-Path $work "wrapper-$name"
    $cmake=@('-S',(Join-Path $repo 'src/OpenCvSharp.Native'),'-B',$wrapper,'-G',$generator,'-DCMAKE_BUILD_TYPE=Release',
        '-DCMAKE_EXPORT_COMPILE_COMMANDS=ON',"-DOPENCV_CSHARP_RUNTIME_PROFILE=$name","-DOPENCV_CSHARP_OPENCV_BUILD_LIST=$($profile.buildList)","-DOPENCV_CSHARP_OPENCV_DIR=$config")
    if($windows){$cmake+=@('-A','x64','-T','host=x64')}
    Tool "$name-configure" cmake $cmake
    Tool "$name-build" cmake @('--build',$wrapper,'--config','Release')
    Tool "$name-ctest" ctest @('--test-dir',$wrapper,'-C','Release','--output-on-failure')
    if([IO.File]::ReadAllText((Join-Path $out "$name-ctest.stdout.log")) -notmatch '100% tests passed, 0 tests failed out of 3'){throw 'All three native tests are required.'}
    $stage=Join-Path $out "$name-runtime";[void][IO.Directory]::CreateDirectory($stage)
    $loader=if($windows){Join-Path $wrapper 'Release/JYPPX.OpenCV.Native.dll'}else{Join-Path $wrapper 'libJYPPX.OpenCV.Native.so'}
    Copy-Item -LiteralPath $loader -Destination $stage
    foreach($module in $profile.modules){
        if($windows){Copy-Item -LiteralPath (Join-Path $runtime "opencv_${module}510.dll") -Destination $stage}
        else{foreach($suffix in @('','.501','.5.1.0')){Copy-Item -LiteralPath (Join-Path $runtime "libopencv_$module.so$suffix") -Destination $stage}}
    }
    if(-not $windows){Tool "$name-elf" python3 @((Join-Path $repo 'scripts/Audit-Linux51Runtime.py'),'--directory',$stage,'--profile',$name,'--output',(Join-Path $out "$name-elf.json"))}
    $profiles+=[ordered]@{profile=$name;upstreamBuildProfile='full';separateMinimalUpstreamBuild=$false;ctestPassed=3;modules=@($profile.modules);files=@(Get-ChildItem -LiteralPath $stage -File|Sort-Object Name|ForEach-Object{Row $_.FullName})}
}
Tool 'libpng-final' pwsh @('-NoProfile','-File',(Join-Path $repo 'scripts/Apply-LibPng51StreamPatch.ps1'),'-OpenCvSourceDir',$opencv,'-CheckOnly')
Tool 'protobuf-final' pwsh @('-NoProfile','-File',(Join-Path $repo 'scripts/Apply-Protobuf51SecurityPatch.ps1'),'-OpenCvSourceDir',$opencv,'-CheckOnly')
$modified=@(& git -C $opencv diff --name-only|Sort-Object -CaseSensitive)
$expected=@('modules/photo/src/ccm/ccm.cpp','3rdparty/libpng/pngrutil.c','3rdparty/protobuf/src/google/protobuf/extension_set_inl.h',
    '3rdparty/protobuf/src/google/protobuf/wire_format.cc','3rdparty/protobuf/src/google/protobuf/wire_format_lite.h'|Sort-Object -CaseSensitive)
if(($modified -join '|') -cne ($expected -join '|')){throw 'Unexpected upstream source changes.'}
& git -C $contrib diff --quiet
if($LASTEXITCODE -ne 0){throw 'Contrib source changed.'}
$record=[ordered]@{schemaVersion=1;status='verified-local-libpng-runtime-build';baseCommit=(& git -C $repo rev-parse HEAD);worktreeChangesIncluded=$true;
    openCvVersion='5.1.0';rid=$rid;upstreamCommit='e4f78fbcf1a773fbed69e14500e8b734963eb585';contribCommit='b67a855188a3d683813731010f6d39ac614733a4';
    modifiedOpenCvFiles=$modified;buildPlan=$plan;profiles=$profiles;steps=@($steps.ToArray());executedInputs=(Get-Content (Join-Path $out 'executed-inputs.json') -Raw|ConvertFrom-Json);
    limits=[ordered]@{publicationAllowed=$false;hostedValidated=$false;activeSupportPromoted=$false;packageConsumersValidated=$false;allRidsRemediated=$false;completeComponentReview=$false}}
Json (Join-Path $out 'build.json') $record
Write-Host "LIBPNG_51_RUNTIME_BUILD_OK rid=$rid profiles=2 ctest=6 output=$out"
