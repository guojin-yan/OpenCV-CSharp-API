param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$workflowPath = Join-Path $repo '.github/workflows/codec-native-libfuzzer.yml'
$cmakePath = Join-Path $repo 'native/fuzz/CMakeLists.txt'
$fuzzerPath = Join-Path $repo 'native/fuzz/ImDecodeFuzzer.cpp'
$seedPath = Join-Path $repo 'native/fuzz/SeedGenerator.cpp'
$measurePath = Join-Path $repo 'scripts/Measure-CodecNativeLibfuzzer.py'
$receiptVerifierPsPath = Join-Path $repo 'scripts/Test-CodecNativeLibfuzzerEvidence.ps1'
$receiptVerifierPyPath = Join-Path $repo 'scripts/Test-CodecNativeLibfuzzerEvidence.py'
$runnerTestPath = Join-Path $repo 'scripts/test_codec_native_libfuzzer.py'
$aggregateGuardPath = Join-Path $repo 'scripts/Test-CodecNativeMutationAllEvidence.ps1'
$schemaPath = Join-Path $repo 'packaging/codec/codec-native-libfuzzer-5.1.0-evidence.schema.json'
foreach ($path in @($workflowPath, $cmakePath, $fuzzerPath, $seedPath, $measurePath, $receiptVerifierPsPath, $receiptVerifierPyPath, $runnerTestPath, $aggregateGuardPath, $schemaPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required codec libFuzzer input is missing: $path" }
}

$workflow = [IO.File]::ReadAllText($workflowPath)
$cmake = [IO.File]::ReadAllText($cmakePath)
$fuzzer = [IO.File]::ReadAllText($fuzzerPath)
$measure = [IO.File]::ReadAllText($measurePath)
$revision = 'e4f78fbcf1a773fbed69e14500e8b734963eb585'
$requiredWorkflow = @(
    'schedule:',
    'workflow_dispatch:',
    'runs-on: ubuntu-24.04',
    'permissions:',
    'contents: read',
    'clang-18',
    '-DWITH_PROTOBUF=OFF',
    'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1',
    'actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a',
    $revision,
    'lib/cmake/opencv5',
    'Measure-CodecNativeLibfuzzer.py',
    'retention-days: 30'
)
foreach ($token in $requiredWorkflow) {
    if (-not $workflow.Contains($token)) { throw "Codec native libFuzzer workflow is missing required token: $token" }
}
foreach ($token in @(
    'find_package(OpenEXR 3 CONFIG REQUIRED)',
    'find_package(OpenCV 5.1.0 EXACT REQUIRED COMPONENTS core imgproc imgcodecs)',
    '-fsanitize=fuzzer-no-link,address,undefined',
    '-fsanitize=fuzzer,address,undefined'
)) {
    if (-not $cmake.Contains($token)) { throw "Codec native libFuzzer CMake contract is missing: $token" }
}
foreach ($token in @(
    'LLVMFuzzerTestOneInput',
    'kMaximumInputBytes = 1024 * 1024',
    'kMaximumDimension = 64',
    'kMaximumPixels = 4096',
    'kMaximumPages = 4',
    'imdecode(',
    'imdecodemulti('
)) {
    if (-not $fuzzer.Contains($token)) { throw "Native fuzz target is missing limit or decoder coverage: $token" }
}
foreach ($token in @(
    'OPENCV_IO_MAX_IMAGE_WIDTH',
    'OPENCV_IO_MAX_IMAGE_HEIGHT',
    'OPENCV_IO_MAX_IMAGE_PIXELS',
    'MAX_INPUT_BYTES = 1024 * 1024',
    'TIMEOUT_SECONDS = 5',
    'RSS_LIMIT_MB = 2048',
    'fuzzerSeed',
    'minimize_crash=1',
    'newCorpusEntryCount',
    'sourceInputs'
)) {
    if (-not $measure.Contains($token)) { throw "Native fuzz runner is missing required bound or evidence field: $token" }
}
Write-Host 'CODEC_NATIVE_LIBFUZZER_WORKFLOW_OK source=opencv-5.1.0 coverage=libfuzzer sanitizers=asan,ubsan limits=verified'
