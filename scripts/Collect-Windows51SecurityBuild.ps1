[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ProducerRoot,
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Windows51Security.Common.ps1')
. (Join-Path $PSScriptRoot 'WindowsBuildInputRetention.Common.ps1')
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$root = (Resolve-Path -LiteralPath $ProducerRoot).Path
$producer = Get-Content (Join-Path $root 'producer.json') -Raw | ConvertFrom-Json
$inputs = Get-Content (Join-Path $root 'inputs.json') -Raw | ConvertFrom-Json
$plan = Get-Content (Join-Path $root 'build-plan.stdout.log') -Raw | ConvertFrom-Json
$commit = ([string](& git -C $repo rev-parse HEAD)).Trim()
Assert-Windows51Security ($IsWindows -and $LASTEXITCODE -eq 0 -and $env:GITHUB_ACTIONS -ceq 'true' -and
    $env:GITHUB_REPOSITORY -ceq 'guojin-yan/OpenCV-CSharp-API' -and $commit -ceq $env:GITHUB_SHA -and
    $producer.sourceCommit -ceq $commit -and $inputs.sourceCommit -ceq $commit -and $producer.runId -ceq $env:GITHUB_RUN_ID -and
    $producer.status -ceq 'verified-hosted-preview-only' -and $producer.rid -cin @('win-arm64', 'win-x86') -and
    $producer.ctestPassed -eq 3 -and -not $producer.publicationAllowed -and -not $producer.activeIdentityPromoted -and
    $producer.upstream.opencvCommit -ceq 'e4f78fbcf1a773fbed69e14500e8b734963eb585' -and
    $producer.upstream.contribCommit -ceq 'b67a855188a3d683813731010f6d39ac614733a4') 'Expected the real same-run security producer.'
$arm64 = $producer.rid -ceq 'win-arm64'
$expectedHost = if ($arm64) { 'Arm64' } else { 'X64' }
Assert-Windows51Security ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ceq $expectedHost -and
    [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString() -ceq $expectedHost -and
    $producer.nativeArchitecture -ceq $(if ($arm64) { 'Arm64' } else { 'X86' })) 'Security probe runner/target architecture differs.'
$work = $root + '-work'
foreach ($directory in @($plan.BuildDir, $plan.InstallRoot)) {
    Assert-Windows51Security (([IO.Path]::GetFullPath($directory)).StartsWith($work + '\', [StringComparison]::OrdinalIgnoreCase)) 'Security build directory escaped producer workspace.'
}
$source = Join-Path $work 'source/opencv-5.1.0'
$patch = & (Join-Path $repo 'scripts/Apply-Protobuf51SecurityPatch.ps1') -OpenCvSourceDir $source -CheckOnly | ConvertFrom-Json
$output = Join-Path $root 'security'
Assert-Windows51Security (-not (Test-Path $output)) 'Use a fresh security retention directory.'
[void][IO.Directory]::CreateDirectory($output)
$retained = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
function Retain([string]$Path, [string]$Name) {
    Assert-Windows51Security ((Test-Path -LiteralPath $Path -PathType Leaf) -and -not $retained.ContainsKey($Name)) ('Missing or duplicate security file: ' + $Name)
    $retained.Add($Name, $Path)
    # Preserve each original input immediately, including an incomplete run.
    # A later compiler/probe/parser failure must leave inspectable raw bytes.
    $copy = Join-Path $output ('retained-inputs/' + $Name)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
    Copy-Item -LiteralPath $Path -Destination $copy
}
$sourceInputs = foreach ($name in @('.github/workflows/windows-51-security-rebuild.yml', 'scripts/Collect-Windows51SecurityBuild.ps1',
    'scripts/Windows51Security.Common.ps1', 'scripts/WindowsBuildInputRetention.Common.ps1', 'scripts/Test-Windows51SecurityBuild.ps1',
    'scripts/Apply-Protobuf51SecurityPatch.ps1', 'tools/ProtobufMessageSetProbe/Program.cpp',
    'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch')) {
    Retain (Join-Path $repo $name) ('executed/' + $name)
    Get-Windows51SecurityFile (Join-Path $repo $name) $name
}
foreach ($file in Get-ChildItem -LiteralPath (Join-Path $source '3rdparty/protobuf/src') -Recurse -File) {
    Retain $file.FullName ('source/' + [IO.Path]::GetRelativePath($source, $file.FullName).Replace('\', '/'))
}
$bindings = foreach ($file in $producer.nativeFiles) {
    $built = if ($file.path -ceq 'JYPPX.OpenCV.Native.dll') { Join-Path $work ('native/Release/' + $file.path) } else { Join-Path $plan.BuildDir ('bin/Release/' + $file.path) }
    $packaged = Join-Path $work ('package-expanded/runtimes/' + $producer.rid + '/native/' + $file.path)
    foreach ($path in @($built, $packaged)) {
        Assert-Windows51Security ((Get-Item $path).Length -eq $file.bytes -and (Get-Windows51SecurityHash $path) -ceq $file.sha256) 'Built DLL differs from packaged native bytes.'
    }
    [ordered]@{ buildPath = $built; packagePath = $packaged; bytes = $file.bytes; sha256 = $file.sha256 }
}
$library = Join-Path $plan.BuildDir '3rdparty/lib/Release/libprotobuf.lib'
$probe = $null
if ($producer.profile -ceq 'full') {
    Retain $library 'library/libprotobuf.lib'
    $logs = @(Get-ChildItem $plan.BuildDir -Recurse -File | Where-Object {
        $_.FullName -match '[\\/](?:libprotobuf|opencv_dnn)\.tlog[\\/]' -and $_.Name -match '\.(?:read|write)\.\d+\.tlog$'
    })
    Assert-Windows51Security ($logs.Count -ge 5) 'Missing original Protobuf/DNN tracking logs.'
    foreach ($file in $logs) {
        Retain $file.FullName ('tracking/' + [IO.Path]::GetRelativePath($plan.BuildDir, $file.FullName).Replace('\', '/'))
        if (Test-Windows51SecurityDependencyLog $file.Name) {
            try { $null = Read-Windows51SecurityTrackingLog ([IO.File]::ReadAllBytes($file.FullName)) }
            catch { throw "Invalid retained tracking log '$($file.FullName)': $_" }
        }
    }
    $compiler = [string]$inputs.host.compiler
    $compilerSuffix = if ($arm64) { '[\\/]Hostarm64[\\/]arm64[\\/]cl\.exe$' } else { '[\\/]Hostx64[\\/]x86[\\/]cl\.exe$' }
    Assert-Windows51Security ($compiler -match $compilerSuffix -and (Test-Path $compiler)) 'Expected the actual target compiler.'
    $vs = ($compiler -split '(?i)[\\/]VC[\\/]Tools[\\/]MSVC[\\/]')[0]
    $devcmd = Join-Path $vs 'Common7/Tools/VsDevCmd.bat'
    $hostArgument = if ($arm64) { 'arm64' } else { 'x64' }; $targetArgument = if ($arm64) { 'arm64' } else { 'x86' }
    $environmentLines = @(& cmd.exe /d /s /c ('call "' + $devcmd + '" -no_logo -host_arch=' + $hostArgument + ' -arch=' + $targetArgument + ' >nul && set'))
    Assert-Windows51Security ($LASTEXITCODE -eq 0) 'Cannot initialize security compiler environment.'
    foreach ($line in $environmentLines) {
        if ($line -match '^(PATH|INCLUDE|LIB|LIBPATH|VCINSTALLDIR|VCToolsInstallDir|WindowsSdkDir|WindowsSDKVersion|UniversalCRTSdkDir|UCRTVersion)=(.*)$') { [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process') }
    }
    $probeDir = Join-Path $output 'probe'; [void][IO.Directory]::CreateDirectory($probeDir)
    $binary = Join-Path $probeDir 'probe.exe'
    $program = Join-Path $repo 'tools/ProtobufMessageSetProbe/Program.cpp'
    $arguments = @('/nologo', '/EHsc', '/MD', '/O2', '/DNDEBUG', '/std:c++17', ('/I' + (Join-Path $source '3rdparty/protobuf/src')),
        $program, $library, ('/Fe:' + $binary), ('/Fo:' + (Join-Path $probeDir 'probe.obj')))
    Invoke-Windows51SecurityProcess $compiler $arguments $probeDir (Join-Path $probeDir 'compile') 120
    $machine = Get-Windows51SecurityPeMachine ([IO.File]::ReadAllBytes($binary))
    Assert-Windows51Security ($machine -eq $(if ($arm64) { 0xaa64 } else { 0x014c })) 'Compiled probe target differs.'
    Invoke-Windows51SecurityProcess $binary @() $probeDir (Join-Path $probeDir 'execute') 15
    $result = Get-Content (Join-Path $probeDir 'execute.stdout.log') -Raw | ConvertFrom-Json
    Assert-Windows51FixedProbe $result
    Assert-Windows51Security ((Get-Item (Join-Path $probeDir 'execute.stderr.log')).Length -eq 0) 'Unexpected probe stderr.'
    foreach ($name in @('probe.exe', 'compile.stdout.log', 'compile.stderr.log', 'execute.stdout.log', 'execute.stderr.log')) { Retain (Join-Path $probeDir $name) ('probe/' + $name) }
    $probe = [ordered]@{ library = Get-Windows51SecurityFile $library 'library/libprotobuf.lib'; libraryBuildPath = $library; compiler = Get-Windows51SecurityFile $compiler $compiler
        source = Get-Windows51SecurityFile $program 'tools/ProtobufMessageSetProbe/Program.cpp'; binary = Get-Windows51SecurityFile $binary 'probe/probe.exe'
        compileCommand = @($compiler) + $arguments; compileExitCode = 0; executeExitCode = 0; timeoutSeconds = 15; addressSpaceLimitBytes = $null; result = $result }
} else {
    Assert-Windows51Security ($producer.profile -ceq 'mini' -and -not (Test-Path $library) -and
        @(Get-ChildItem $plan.BuildDir -Recurse -File | Where-Object { $_.FullName -match '[\\/]libprotobuf\.tlog[\\/]' }).Count -eq 0) 'Mini unexpectedly compiled Protobuf.'
}
$files = foreach ($name in @($retained.Keys | Sort-Object -CaseSensitive)) { Get-Windows51SecurityFile $retained[$name] $name }
$archivePath = Join-Path $output 'inputs.zip'
$archive = [IO.Compression.ZipFile]::Open($archivePath, [IO.Compression.ZipArchiveMode]::Create)
try { foreach ($file in $files) { Add-WindowsRetentionFile $archive $retained[$file.path] $file.path } } finally { $archive.Dispose() }
$record = [ordered]@{ schemaVersion = 1; status = 'verified-hosted-security-build-only'; cve = 'CVE-2022-1941'; openCvVersion = '5.1.0'
    rid = $producer.rid; profile = $producer.profile; hosted = $true; sourceCommit = $commit; runId = $producer.runId
    host = $inputs.host; producer = Get-Windows51SecurityFile (Join-Path $root 'producer.json') 'producer.json'; sourceInputs = @($sourceInputs)
    sourcePatch = $patch; sourceRoot = $source; nativeFiles = @($producer.nativeFiles); nativeBindings = @($bindings); packages = @($producer.packages)
    protobufBuilt = ($producer.profile -ceq 'full'); probe = $probe; files = @($files); archive = Get-Windows51SecurityFile $archivePath 'inputs.zip'
    limits = [ordered]@{ allRidsRemediated = $false; historicalCandidatesRemediated = $false; completeThirdPartyReview = $false
        finalLinkedMemberSelectionProven = $false; finalReleaseSbomApproved = $false; activeIdentityPromoted = $false; publicationAllowed = $false } }
Save-WindowsRetentionJson (Join-Path $output 'build.json') $record
$null = Read-Windows51SecuritySnapshot $output
Write-Host "WINDOWS_51_SECURITY_BUILD_OK rid=$($producer.rid) profile=$($producer.profile) fixed_cases=$(if ($null -ne $probe) { 18 } else { 0 }) publication=false"
