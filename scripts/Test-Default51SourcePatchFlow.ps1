[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [string]$OutputPath = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $PSScriptRoot 'HistoricalBuild51.Common.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('opencv-default51-fixtures-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $repo 'packaging/release/opencv-5.1.0-protobuf-security/source-review.zip'))
$targets = @('extension_set_inl.h', 'wire_format.cc', 'wire_format_lite.h', 'stubs/common.h') | ForEach-Object { '3rdparty/protobuf/src/google/protobuf/' + $_ }
$pngZip = [IO.Compression.ZipFile]::OpenRead((Join-Path $repo 'packaging/release/opencv-5.1.0-libpng-review/evidence.zip'))
$pngTargets = @('3rdparty/libpng/png.h','3rdparty/libpng/pngrutil.c')
$photo = 'modules/photo/src/ccm/ccm.cpp'
$apply = Join-Path $repo 'scripts/Apply-OpenCvSourcePatches.ps1'
$artifact = Join-Path $repo 'scripts/New-RuntimeInputArtifact.ps1'
$inputPaths = @('scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1',
    'scripts/Build-OpenCV.ps1', 'scripts/New-RuntimeInputArtifact.ps1', 'scripts/HistoricalBuild51.Common.ps1',
    'scripts/LibPng51DefaultHistory.Common.ps1', 'scripts/LibPng51DefaultHistory.py',
    'packaging/release/opencv-5.1.0-libpng-default-flow-evolution.json',
    'scripts/Apply-LibPng51StreamPatch.ps1', 'packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch',
    'scripts/Test-Default51SourcePatchFlow.ps1', 'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch')
$testedInputs = @($inputPaths | Sort-Object -CaseSensitive | ForEach-Object {
    $text = ConvertTo-Historical51CanonicalText ([IO.File]::ReadAllText((Join-Path $repo $_)))
    [ordered]@{ path = $_; bytes = [Text.Encoding]::UTF8.GetByteCount($text); sha256 = Get-Historical51TextHash $text }
})
$negative = 0
function Put([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function Fixture([string]$Name, [bool]$CrLf = $false) {
    $source = Join-Path $root $Name
    foreach ($name in $targets) {
        $reader = [IO.StreamReader]::new($zip.GetEntry('original/' + $name).Open())
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($CrLf) { $text = $text.Replace("`n", "`r`n") }
        Put (Join-Path $source $name) $text
    }
    foreach ($name in $pngTargets) {
        $reader = [IO.StreamReader]::new($pngZip.GetEntry('original/' + $name).Open())
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($CrLf) { $text = $text.Replace("`n", "`r`n") }
        Put (Join-Path $source $name) $text
    }
    Put (Join-Path $source $photo) "    RGBBase_& cs;`n"
    Put (Join-Path $source 'LICENSE') 'OpenCV license fixture (not a distributable binary)'
    return $source
}
function Fingerprint([string]$Source) {
    @(@($targets) + @($pngTargets) + @($photo) | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $Source $_)).Hash }) -join '|'
}
function Reject([scriptblock]$Operation) {
    $rejected = $false
    try { $null = & $Operation } catch { $rejected = $true }
    if (-not $rejected) { throw 'An invalid default-flow input was accepted.' }
    $script:negative++
}
try {
    foreach ($lineEnding in @('LF', 'CRLF')) {
        $source = Fixture $lineEnding ($lineEnding -ceq 'CRLF')
        $patches = @(& $apply -OpenCvSourceDir $source | ConvertFrom-Json)
        if ($patches.Count -ne 3 -or $patches[2].Cve -cne 'CVE-2026-46675' -or $patches[2].Status -cne 'applied' -or $patches[1].Cve -cne 'CVE-2022-1941' -or $patches[1].Status -cne 'applied') { throw 'Default patch closure is incomplete.' }
        $before = Fingerprint $source
        $again = @(& $apply -OpenCvSourceDir $source | ConvertFrom-Json)
        if ($again[1].Status -cne 'already-applied' -or $again[2].Status -cne 'already-applied' -or (Fingerprint $source) -cne $before) { throw 'Default patch application is not idempotent.' }
        $tail = @(& $apply -OpenCvSourceDir $source 6>&1 | Select-Object -Last 1 | ConvertFrom-Json)
        if ($tail.Count -ne 3 -or $tail[2].Cve -cne 'CVE-2026-46675' -or $tail[1].Cve -cne 'CVE-2022-1941') { throw 'Shell tail does not receive the complete JSON patch evidence.' }
    }
    $legacy = Join-Path $root '5.0.0'
    Put (Join-Path $legacy $photo) '    RGBBase_& cs;'
    $legacyResult = @(& $apply -OpenCvSourceDir $legacy -OpenCvVersion '5.0.0' | ConvertFrom-Json)
    if ($legacyResult.Count -ne 1 -or $legacyResult[0].Path -cne 'packaging/runtime/patches/opencv-5.0.0-photo-ccm-instance-color-space.patch') { throw '5.0 source compatibility regressed.' }

    $native = Join-Path $root 'native'
    Put (Join-Path $native 'JYPPX.OpenCV.Native.dll') 'fixture loader, not a loadable PE'
    $matrix = Get-Content (Join-Path $repo 'packaging/runtime/runtime-package-matrix.json') -Raw | ConvertFrom-Json
    foreach ($module in @($matrix.profiles | Where-Object name -CEQ 'full')[0].modules) {
        Put (Join-Path $native "opencv_${module}510.dll") 'fixture module, not a loadable PE'
    }
    $contrib = Join-Path $root 'contrib'
    Put (Join-Path $contrib 'LICENSE') 'contrib license fixture'
    $out = Join-Path $root 'runtime-inputs'
    $sentinel = Join-Path $out 'win-x64-mini/keep.txt'
    Put $sentinel 'preserve this pre-existing artifact on rejection'
    foreach ($bad in @('original', 'partial', 'version', 'drift', 'photo')) {
        $source = Fixture "bad-$bad"
        if ($bad -ceq 'partial') { Copy-Item (Join-Path $root ('LF/' + $targets[0])) (Join-Path $source $targets[0]) }
        if ($bad -ceq 'version') { Put (Join-Path $source $targets[-1]) '#define GOOGLE_PROTOBUF_VERSION 3019002' }
        if ($bad -ceq 'drift') { [IO.File]::AppendAllText((Join-Path $source $targets[0]), '// unexpected edit') }
        if ($bad -ceq 'photo') { Put (Join-Path $source $photo) 'unknown CCM declaration' }
        $before = Fingerprint $source
        if ($bad -cne 'original') { Reject { & $apply -OpenCvSourceDir $source } }
        # Isolate the security check from the existing photo requirement.
        if ($bad -cne 'photo') { Put (Join-Path $source $photo) '    RGBBase_ cs;' }
        $artifactBefore = Fingerprint $source
        Reject { & $artifact -Rid win-x64 -RuntimeProfile mini -NativeRuntimeDir $native -OpenCvRuntimeDir $native -OpenCvSourceDir $source -OutputRoot $out }
        if ((Fingerprint $source) -cne $artifactBefore -or -not (Test-Path -LiteralPath $sentinel)) { throw 'Rejected packaging mutated source or existing output.' }
        if ($bad -cne 'photo') { Put (Join-Path $source $photo) "    RGBBase_& cs;`n" }
        if ((Fingerprint $source) -cne $before) { throw 'Rejected patch application changed source.' }
    }
    foreach ($badPng in @('version','drift')) {
        $source = Fixture "bad-png-$badPng"
        $file = Join-Path $source $(if ($badPng -ceq 'version') { $pngTargets[0] } else { $pngTargets[1] })
        [IO.File]::AppendAllText($file,'/* unreviewed libpng input */')
        $before = Fingerprint $source
        Reject { & $apply -OpenCvSourceDir $source }
        if ((Fingerprint $source) -cne $before) { throw 'libpng rejection partially patched Protobuf/photo input.' }
        $null = & (Join-Path $repo 'scripts/Apply-Protobuf51SecurityPatch.ps1') -OpenCvSourceDir $source
        Put (Join-Path $source $photo) '    RGBBase_ cs;'
        $before = Fingerprint $source
        Reject { & $artifact -Rid win-x64 -RuntimeProfile mini -NativeRuntimeDir $native -OpenCvRuntimeDir $native -OpenCvSourceDir $source -OutputRoot $out }
        if ((Fingerprint $source) -cne $before -or -not (Test-Path -LiteralPath $sentinel)) { throw 'libpng artifact rejection modified source or existing output.' }
    }
    foreach ($profile in @('full', 'mini')) {
        $source = Join-Path $root 'LF'
        & $artifact -Rid win-x64 -RuntimeProfile $profile -NativeRuntimeDir $native -OpenCvRuntimeDir $native `
            -OpenCvSourceDir $source -OpenCvContribSourceDir $contrib -OutputRoot $out
        $provenance = Get-Content (Join-Path $out "win-x64-$profile/runtime-input.provenance.json") -Raw | ConvertFrom-Json
        if ($provenance.OpenCvSourcePatches.Count -ne 3 -or $provenance.OpenCvSourcePatches[2].Cve -cne 'CVE-2026-46675' -or -not $provenance.OpenCvSourcePatches[2].CheckOnly -or -not $provenance.OpenCvSourcePatches[1].CheckOnly -or
            $provenance.OpenCvSourcePatches[1].Targets.Count -ne 3 -or $provenance.OpenCvSourcePatchTools.Count -ne 3) { throw 'Runtime input provenance omits validated security inputs.' }
        foreach ($tool in $provenance.OpenCvSourcePatchTools) {
            if ((Get-Historical51TextHash ([IO.File]::ReadAllText((Join-Path $repo $tool.Path)))) -cne $tool.CanonicalSha256) { throw 'Provenance tool hash mismatch.' }
        }
    }

    # Execute the real Build-OpenCV entrypoint and real CMake. The small project
    # checks source hashes while configuring; this is an ordering fixture, not a
    # new OpenCV build or a new security candidate.
    $work = Join-Path $root 'build-entry'
    $source = Fixture 'build-entry/source/opencv-5.1.0'
    $cmake = @'
cmake_minimum_required(VERSION 3.20)
project(Default51PatchOrdering NONE)
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/modules/photo/src/ccm/ccm.cpp" photo)
if(NOT photo MATCHES "RGBBase_ cs;")
  message(FATAL_ERROR "Photo patch did not precede configure")
endif()
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/3rdparty/protobuf/src/google/protobuf/extension_set_inl.h" extension)
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/3rdparty/protobuf/src/google/protobuf/wire_format.cc" wire)
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/3rdparty/protobuf/src/google/protobuf/wire_format_lite.h" lite)
foreach(name extension wire lite)
  string(REPLACE "\r\n" "\n" ${name} "${${name}}")
  string(SHA256 ${name} "${${name}}")
endforeach()
if(NOT extension STREQUAL "54935d04afab2bd448d8637447fbdf3443c60f48718fed9d27b6a82515ace69f" OR
   NOT wire STREQUAL "52d8c266a2e3e426b8afa15e7b26b36835eef730256026d0be2172dcbf6373a6" OR
   NOT lite STREQUAL "b0917bc93e9c7cbc2e6109a5f3f7891ec4f6825c5e893327539e3bb4bb5949d2")
  message(FATAL_ERROR "Security patch did not precede configure")
endif()
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/3rdparty/libpng/pngrutil.c" png)
string(REPLACE "\r\n" "\n" png "${png}")
string(SHA256 png "${png}")
if(NOT png STREQUAL "1a493c2e753105bf3a6532156427386cc90f1702db62d69b96b8d90b02a837fe")
  message(FATAL_ERROR "libpng patch did not precede configure")
endif()
file(WRITE "${CMAKE_BINARY_DIR}/patch-order-verified.txt" "four reviewed security hashes checked before configure completed")
install(FILES "${CMAKE_BINARY_DIR}/patch-order-verified.txt" DESTINATION .)
'@
    Put (Join-Path $source 'CMakeLists.txt') $cmake
    $buildArgs = @{ WorkspaceRoot = $work; OpenCvSourceRoot = (Join-Path $work 'source'); BuildList = 'core'; Build = $true }
    if ($IsWindows) { $buildArgs.Rid = 'win-x64'; $buildArgs.Generator = 'Visual Studio 18 2026' }
    else { $buildArgs.Rid = 'ubuntu.22.04-x64'; $buildArgs.Generator = 'Ninja' }
    $before = Fingerprint $source
    $describeArgs = $buildArgs.Clone(); $describeArgs.Remove('Build')
    $plan = & (Join-Path $repo 'scripts/Build-OpenCV.ps1') @describeArgs -DescribeOnly | ConvertFrom-Json
    if ((Fingerprint $source) -cne $before) { throw 'DescribeOnly changed the source.' }
    & (Join-Path $repo 'scripts/Build-OpenCV.ps1') @buildArgs
    if (-not (Test-Path -LiteralPath (Join-Path $plan.InstallRoot 'patch-order-verified.txt'))) { throw 'Default Build-OpenCV configure/build/install ordering was not exercised.' }
    $badWork = Join-Path $root 'bad-build-entry'
    $badSource = Fixture 'bad-build-entry/source/opencv-5.1.0'
    Put (Join-Path $badSource $targets[-1]) '#define GOOGLE_PROTOBUF_VERSION 3019002'
    Put (Join-Path $badSource 'CMakeLists.txt') $cmake
    $badArgs = $buildArgs.Clone(); $badArgs.WorkspaceRoot = $badWork; $badArgs.OpenCvSourceRoot = Join-Path $badWork 'source'
    $badBefore = Fingerprint $badSource
    Reject { & (Join-Path $repo 'scripts/Build-OpenCV.ps1') @badArgs }
    if ((Fingerprint $badSource) -cne $badBefore -or (Test-Path (Join-Path $badWork 'artifacts/opencv-build'))) { throw 'Rejected default build changed source or reached configure.' }

    foreach ($inputFile in $testedInputs) {
        if ((Get-Historical51TextHash ([IO.File]::ReadAllText((Join-Path $repo $inputFile.path)))) -cne $inputFile.sha256) { throw 'Flow inputs changed during execution.' }
    }
    $result = [ordered]@{ schemaVersion = 1; openCvVersion = '5.1.0'; status = 'passed'; platform = if ($IsWindows) { 'windows' } else { 'linux' };
        libpngIntegrated = $true; patchCount = 3; lineEndings = 2; idempotence = $true; legacy50Compatible = $true; runtimeProfiles = @('full', 'mini');
        rejectedInputs = $negative; rejectedInputsPreserveSourceAndOutput = $true; describeOnlyPreservesSource = $true;
        realBuildEntrypoint = $true; realCMakeOrderingFixture = $true; freshOpenCvBuild = $false; binariesValidatedByThisFixture = $false;
        sourceInputs = $testedInputs; fixtureSourceArchiveSha256 = (Get-FileHash (Join-Path $repo 'packaging/release/opencv-5.1.0-protobuf-security/source-review.zip')).Hash.ToLowerInvariant() }
    if ($OutputPath) { Put ([IO.Path]::GetFullPath($OutputPath)) (($result | ConvertTo-Json -Depth 5) + "`n") }
    Write-Host "DEFAULT_51_SOURCE_PATCH_FLOW_OK line_endings=2 profiles=2 negatives=$negative real_cmake_ordering=true fresh_opencv_build=false"
}
finally {
    $pngZip.Dispose()
    $zip.Dispose()
    $full = [IO.Path]::GetFullPath($root)
    $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($parent, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -notmatch '^opencv-default51-fixtures-[a-f0-9]{32}$') { throw 'Unsafe default flow fixture cleanup.' }
    Remove-Item -LiteralPath $full -Recurse -Force
}
