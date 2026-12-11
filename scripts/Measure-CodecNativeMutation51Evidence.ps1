param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [string]$FullNativeRuntimeDir = '',
    [string]$MiniNativeRuntimeDir = '',
    [string]$FullRuntimePackagePath = '',
    [string]$MiniRuntimePackagePath = '',
    [string]$ScratchRoot = '',
    [string]$OutputPath = 'packaging/codec/codec-native-mutation-5.1.0-evidence.json',
    [string]$ExecutionArchivePath = 'packaging/codec/codec-native-mutation-5.1.0/evidence.zip',
    [int]$TimeoutSeconds = 120,
    [long]$MaxWorkingSetGrowthBytes = 268435456
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($TimeoutSeconds -lt 10 -or $TimeoutSeconds -gt 600) { throw 'TimeoutSeconds must be between 10 and 600.' }
if ($MaxWorkingSetGrowthBytes -lt 1) { throw 'MaxWorkingSetGrowthBytes must be positive.' }
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$workRoot = Join-Path $repo 'artifacts/codec-native-mutation51-work'
if ([string]::IsNullOrWhiteSpace($FullNativeRuntimeDir)) { $FullNativeRuntimeDir = Join-Path $workRoot 'full/runtimes/win-x64/native' }
if ([string]::IsNullOrWhiteSpace($MiniNativeRuntimeDir)) { $MiniNativeRuntimeDir = Join-Path $workRoot 'mini/runtimes/win-x64/native' }
if ([string]::IsNullOrWhiteSpace($FullRuntimePackagePath)) { $FullRuntimePackagePath = Join-Path $workRoot 'delivery/feed/JYPPX.OpenCV.runtime.win-x64.5.1.0.nupkg' }
if ([string]::IsNullOrWhiteSpace($MiniRuntimePackagePath)) { $MiniRuntimePackagePath = Join-Path $workRoot 'delivery/feed/JYPPX.OpenCV.runtime.win-x64.mini.5.1.0.nupkg' }
if ([string]::IsNullOrWhiteSpace($ScratchRoot)) { $ScratchRoot = Join-Path $workRoot 'run' }
if (-not [Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::Windows) -or
    [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne [Runtime.InteropServices.Architecture]::X64) {
    throw 'Native codec mutation evidence requires a Windows x64 runner.'
}

function Get-Sha256 {
    param([Parameter(Mandatory)][string]$Path)
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-TextSha256 {
    param([Parameter(Mandatory)][string]$Path)
    $text = [IO.File]::ReadAllText($Path).Replace("`r`n", "`n").Replace("`r", "`n")
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).ToLowerInvariant()
}

function Get-RelativeFullPath {
    param([Parameter(Mandatory)][string]$Path)
    if ([IO.Path]::IsPathRooted($Path)) { return [IO.Path]::GetFullPath($Path) }
    [IO.Path]::GetFullPath((Join-Path $repo ($Path -replace '/', [IO.Path]::DirectorySeparatorChar)))
}

function Get-RuntimePackageEvidence {
    param(
        [Parameter(Mandatory)][string]$Profile,
        [Parameter(Mandatory)][string]$RuntimeDirectory,
        [Parameter(Mandatory)][string]$PackagePath
    )
    $runtimePath = (Resolve-Path -LiteralPath $RuntimeDirectory).Path
    $packageFullPath = (Resolve-Path -LiteralPath $PackagePath).Path
    $expectedName = if ($Profile -ceq 'full') { 'JYPPX.OpenCV.runtime.win-x64.5.1.0.nupkg' } else { 'JYPPX.OpenCV.runtime.win-x64.mini.5.1.0.nupkg' }
    $expectedHash = if ($Profile -ceq 'full') { 'c966ece8b9cf271ff1cdcba046df136ad80edd1e7fecb46c4f292ecac9fbaeb0' } else { '490f77cccd0f3879b1d28a304aee82c19f098d9a0823cb7d581e08dcfae74be2' }
    if ([IO.Path]::GetFileName($packageFullPath) -cne $expectedName -or (Get-Sha256 $packageFullPath) -cne $expectedHash) {
        throw "Unexpected exact OpenCV 5.1.0 $Profile runtime package identity."
    }
    $expectedCount = if ($Profile -ceq 'full') { 18 } else { 7 }
    $runtimeFiles = @(Get-ChildItem -LiteralPath $runtimePath -File -Filter '*.dll')
    if ($runtimeFiles.Count -ne $expectedCount) { throw "Expected $expectedCount $Profile runtime DLLs; found $($runtimeFiles.Count)." }
    $runtimeByName = @{}
    foreach ($file in $runtimeFiles) { $runtimeByName[$file.Name] = $file }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($packageFullPath)
    try {
        $entries = @($archive.Entries | Where-Object { $_.FullName -match '^runtimes/win-x64/native/[^/]+\.dll$' })
        $entries = @($entries | Sort-Object -Property FullName -CaseSensitive)
        if ($entries.Count -ne $expectedCount) { throw "Runtime package has an unexpected $Profile native payload count." }
        $payload = [System.Collections.Generic.List[object]]::new()
        foreach ($entry in $entries) {
            $name = [IO.Path]::GetFileName($entry.FullName)
            if (-not $runtimeByName.ContainsKey($name) -or ($name -cne 'JYPPX.OpenCV.Native.dll' -and $name -notmatch '510\.dll$')) { throw "$Profile package/runtime payload name mismatch: $name." }
            $stream = $entry.Open()
            try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() }
            finally { $stream.Dispose() }
            $file = $runtimeByName[$name]
            $fileHash = Get-Sha256 $file.FullName
            if ([int64]$entry.Length -ne [int64]$file.Length -or $hash -cne $fileHash) { throw "$Profile package/runtime payload mismatch: $name." }
            $payload.Add([ordered]@{ name = $name; bytes = [int64]$file.Length; sha256 = $fileHash })
        }
        if ($payload.Count -ne $runtimeByName.Count) { throw "$Profile runtime directory contains files absent from the exact package." }
    }
    finally { $archive.Dispose() }
    [ordered]@{
        profile = $Profile
        packageFileName = [IO.Path]::GetFileName($packageFullPath)
        packageSha256 = Get-Sha256 $packageFullPath
        nativeDllCount = $expectedCount
        payload = @($payload)
    }
}

function Get-ProcessTreeWorkingSet {
    param([Parameter(Mandatory)][int]$RootProcessId)
    $processes = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)
    $ids = [System.Collections.Generic.HashSet[int]]::new()
    [void]$ids.Add($RootProcessId)
    $changed = $true
    while ($changed) {
        $changed = $false
        foreach ($item in $processes) {
            $pidValue = [int]$item.ProcessId
            if (-not $ids.Contains($pidValue) -and $ids.Contains([int]$item.ParentProcessId)) {
                [void]$ids.Add($pidValue)
                $changed = $true
            }
        }
    }
    [long]$sum = 0
    foreach ($item in $processes) { if ($ids.Contains([int]$item.ProcessId)) { $sum += [long]$item.WorkingSetSize } }
    return $sum
}

function Invoke-NativeMutationFramework {
    param(
        [Parameter(Mandatory)][string]$Profile,
        [Parameter(Mandatory)][string]$Framework,
        [Parameter(Mandatory)][string]$RuntimePath,
        [Parameter(Mandatory)][string]$ArtifactsPath,
        [Parameter(Mandatory)][string]$ResultsRoot,
        [Parameter(Mandatory)][string]$CaptureRoot,
        [Parameter(Mandatory)][string]$DotnetPath,
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [Parameter(Mandatory)][string]$TempPath,
        [int]$Timeout,
        [long]$WorkingSetLimit
    )
    $key = "$Profile-$Framework"
    $buildLogName = "$key-build.log"
    $testLogName = "$key-test.log"
    $trxName = "$key.trx"
    $buildLogPath = Join-Path $CaptureRoot $buildLogName
    $testLogPath = Join-Path $CaptureRoot $testLogName
    $resultsPath = Join-Path $ResultsRoot $key
    New-Item -ItemType Directory -Force -Path $resultsPath | Out-Null
    $frameworkProperty = '-p:TargetFrameworks=' + $Framework
    $restoreLogName = "$key-restore.log"
    $restoreOutput = @(& $DotnetPath restore $ProjectPath '--artifacts-path' $ArtifactsPath $frameworkProperty '--source' 'https://api.nuget.org/v3/index.json' '--verbosity' 'minimal' 2>&1)
    $restoreExit = $LASTEXITCODE
    [IO.File]::WriteAllText((Join-Path $CaptureRoot $restoreLogName), (($restoreOutput -join [Environment]::NewLine) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
    if ($restoreExit -ne 0) { throw "Native codec mutation restore failed for $key with exit code $restoreExit." }
    $buildArguments = @('build', $ProjectPath, '-c', 'Release', '-f', $Framework, $frameworkProperty, '--no-restore', '--artifacts-path', $ArtifactsPath, ('-p:OpenCvNativeRuntimeDir=' + $RuntimePath), '--verbosity', 'minimal')
    $buildOutput = @(& $DotnetPath @buildArguments 2>&1)
    $buildExit = $LASTEXITCODE
    $buildText = $buildOutput -join [Environment]::NewLine
    [IO.File]::WriteAllText($buildLogPath, $buildText + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    if ($buildExit -ne 0) { throw "Native codec mutation build failed for $key with exit code $buildExit." }
    $assemblies = @(Get-ChildItem -LiteralPath (Join-Path $ArtifactsPath 'bin/OpenCvSharp.Tests') -Recurse -File -Filter 'OpenCvSharp.Tests.dll')
    if ($assemblies.Count -ne 1) { throw "Expected one isolated test assembly for $key." }
    $outputDir = $assemblies[0].DirectoryName
    $expectedRuntime = @(Get-ChildItem -LiteralPath $RuntimePath -File -Filter '*.dll')
    $outputRuntime = @(Get-ChildItem -LiteralPath $outputDir -File | Where-Object { $_.Name -cmatch '^opencv_.*\.dll$|^JYPPX\.OpenCV\.Native\.dll$' })
    if ($outputRuntime.Count -ne $expectedRuntime.Count) { throw "Native test output payload count differs for $key." }
    foreach ($dll in $expectedRuntime) {
        $outputDll = Join-Path $outputDir $dll.Name
        if (-not (Test-Path -LiteralPath $outputDll -PathType Leaf) -or (Get-Sha256 $outputDll) -cne (Get-Sha256 $dll.FullName)) { throw "Native output DLL differs for $key/$($dll.Name)." }
    }

    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $DotnetPath
    $startInfo.WorkingDirectory = $WorkingDirectory
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    foreach ($argument in @(
        'test', $ProjectPath, '-c', 'Release', '-f', $Framework, $frameworkProperty, '--no-restore', '--no-build', '--artifacts-path', $ArtifactsPath,
        '--filter', 'FullyQualifiedName~ImDecodeDeterministicMutationCorpusStaysWithinNativeBoundary',
        ('-p:OpenCvNativeRuntimeDir=' + $RuntimePath),
        '--logger', "trx;LogFileName=$trxName", '--results-directory', $resultsPath, '--verbosity', 'minimal'
    )) { [void]$startInfo.ArgumentList.Add($argument) }
    $startInfo.Environment['OPENCV_CSHARP_NATIVE_SMOKE'] = '1'
    $startInfo.Environment['TEMP'] = $TempPath
    $startInfo.Environment['TMP'] = $TempPath
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    if (-not $process.Start()) { throw "Could not start native codec mutation process for $key." }
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    [long]$baselineWorkingSet = 0
    [long]$peakWorkingSet = 0
    $timedOut = $false
    while (-not $process.HasExited) {
        try {
            $treeWorkingSet = Get-ProcessTreeWorkingSet -RootProcessId $process.Id
            if ($baselineWorkingSet -eq 0) { $baselineWorkingSet = $treeWorkingSet }
            if ($treeWorkingSet -gt $peakWorkingSet) { $peakWorkingSet = $treeWorkingSet }
        } catch { }
        if ($stopwatch.Elapsed.TotalSeconds -ge $Timeout) {
            $timedOut = $true
            try { $process.Kill($true) } catch { }
            break
        }
        Start-Sleep -Milliseconds 250
    }
    try { $process.WaitForExit() } catch { }
    $stopwatch.Stop()
    try {
        $treeWorkingSet = Get-ProcessTreeWorkingSet -RootProcessId $process.Id
        if ($treeWorkingSet -gt $peakWorkingSet) { $peakWorkingSet = $treeWorkingSet }
        if ($baselineWorkingSet -eq 0) { $baselineWorkingSet = $treeWorkingSet }
    } catch { }
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()
    $exitCode = if ($timedOut) { -1 } else { [int]$process.ExitCode }
    $combined = $stdout + [Environment]::NewLine + $stderr
    [IO.File]::WriteAllText($testLogPath, $combined, [Text.UTF8Encoding]::new($false))
    $growth = [Math]::Max(0L, $peakWorkingSet - $baselineWorkingSet)
    $failureClass = if ($timedOut) {
        'hang'
    } elseif ($combined -match '(?i)OutOfMemoryException|InsufficientMemoryException|out of memory|E_OUTOFMEMORY') {
        'oom'
    } elseif ($exitCode -eq 0) {
        'clean'
    } elseif ($combined -match '(?i)Test Run Failed|Failed!|Xunit\.Sdk|Assert\.') {
        'managed-test-failure'
    } elseif ($combined -match '(?i)Unhandled exception|fatal|unhandled|AccessViolationException') {
        'managed-unhandled-exception'
    } else {
        'crash'
    }
    $resourceLeakObserved = $growth -gt $WorkingSetLimit
    if ($resourceLeakObserved -and $failureClass -eq 'clean') { $failureClass = 'resource-leak' }
    $process.Dispose()
    $trxPath = Join-Path $resultsPath $trxName
    $testCount = 0
    $passed = $false
    if (Test-Path -LiteralPath $trxPath -PathType Leaf) {
        [xml]$trx = Get-Content -LiteralPath $trxPath -Raw
        $counters = $trx.TestRun.ResultSummary.Counters
        $testCount = [int]$counters.total
        $unitTestResult = @($trx.TestRun.Results.UnitTestResult | Where-Object { [string]$_.testName -match 'ImDecodeDeterministicMutationCorpusStaysWithinNativeBoundary' })
        $passed = $null -ne $counters -and $testCount -eq 1 -and [int]$counters.executed -eq 1 -and [int]$counters.passed -eq 1 -and [int]$counters.failed -eq 0 -and [int]$counters.notExecuted -eq 0 -and $unitTestResult.Count -eq 1 -and [string]$unitTestResult[0].outcome -ceq 'Passed'
        Copy-Item -LiteralPath $trxPath -Destination (Join-Path $CaptureRoot $trxName)
    }
    if ($failureClass -eq 'clean' -and -not $passed) { $failureClass = 'test-result-missing-or-incomplete' }
    [ordered]@{
        profile = $Profile
        targetFramework = $Framework
        status = if ($failureClass -eq 'clean') { 'clean' } else { 'failed' }
        failureClass = $failureClass
        exitCode = $exitCode
        passed = $passed
        testCount = $testCount
        nativeSmokeEnabled = $true
        durationMilliseconds = [int64]$stopwatch.ElapsedMilliseconds
        fixtureCount = 14
        baselineProcessTreeWorkingSetBytes = $baselineWorkingSet
        peakProcessTreeWorkingSetBytes = $peakWorkingSet
        processTreeWorkingSetGrowthBytes = $growth
        maxProcessTreeWorkingSetGrowthBytes = $WorkingSetLimit
        resourceLeakObserved = $resourceLeakObserved
        oomCount = if ($failureClass -eq 'oom') { 1 } else { 0 }
        crashCount = if ($failureClass -eq 'crash') { 1 } else { 0 }
        hangCount = if ($failureClass -eq 'hang') { 1 } else { 0 }
        failureSummary = if ($failureClass -eq 'clean') { '' } else { (($combined -replace "`r", ' ') -replace "`n", ' ').Trim().Substring(0, [Math]::Min(512, (($combined -replace "`r", ' ') -replace "`n", ' ').Trim().Length)) }
        buildLog = $buildLogName
        restoreLog = $restoreLogName
        testLog = $testLogName
        trxFile = $trxName
    }
}

$project = Join-Path $repo 'tests/OpenCvSharp.Tests/OpenCvSharp.Tests.csproj'
$manifestPath = Join-Path $repo 'packaging/codec/image-preflight-mutation-corpus.json'
$manifestSchemaPath = Join-Path $repo 'packaging/codec/image-preflight-mutation-corpus.schema.json'
foreach ($path in @($project,$manifestPath,$manifestSchemaPath)) { if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Native codec mutation input is missing: $path" } }
if (-not (Test-Json -LiteralPath $manifestPath -SchemaFile $manifestSchemaPath -ErrorAction Stop)) { throw 'Image preflight mutation corpus failed schema validation.' }
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
if (@($manifest.fixtures).Count -ne 14 -or [bool]$manifest.nativeRuntimeRequired) { throw 'Expected the existing 14-format deterministic corpus.' }
$sourceCommit = ((& git -C $repo rev-parse HEAD 2>$null) | Select-Object -First 1).Trim().ToLowerInvariant()
if ($LASTEXITCODE -ne 0 -or $sourceCommit -notmatch '^[0-9a-f]{40}$') { throw 'Unable to resolve the codec mutation source commit.' }
$dotnet = Get-Command dotnet -ErrorAction Stop
$sdkVersion = ((& $dotnet.Source --version 2>$null) | Select-Object -First 1).Trim()
if ($LASTEXITCODE -ne 0 -or $sdkVersion -notmatch '^10\.0\.\d+$') { throw 'Native codec mutation evidence requires the .NET 10 SDK.' }
$fullRuntime = (Resolve-Path -LiteralPath $FullNativeRuntimeDir).Path
$miniRuntime = (Resolve-Path -LiteralPath $MiniNativeRuntimeDir).Path
$runtimeRows = @(
    Get-RuntimePackageEvidence -Profile 'full' -RuntimeDirectory $fullRuntime -PackagePath $FullRuntimePackagePath
    Get-RuntimePackageEvidence -Profile 'mini' -RuntimeDirectory $miniRuntime -PackagePath $MiniRuntimePackagePath
)
$scratch = Get-RelativeFullPath $ScratchRoot
if ([IO.Path]::GetPathRoot($scratch) -cne [IO.Path]::GetPathRoot($repo)) { throw 'All codec mutation scratch output must stay on the repository drive.' }
$tmpPath = Join-Path $scratch 'tmp'
$nugetPath = Join-Path $scratch 'nuget'
$cliHome = Join-Path $scratch 'dotnet-home'
$artifactsPath = Join-Path $scratch 'dotnet-artifacts'
$resultsPath = Join-Path $scratch 'test-results'
$capturePath = Join-Path $scratch ('captured-' + [Guid]::NewGuid().ToString('N'))
foreach ($directory in @($tmpPath,$nugetPath,$cliHome,$artifactsPath,$resultsPath,$capturePath)) { New-Item -ItemType Directory -Force -Path $directory | Out-Null }
$env:TEMP = $tmpPath
$env:TMP = $tmpPath
$env:DOTNET_CLI_HOME = $cliHome
$env:NUGET_PACKAGES = $nugetPath
$env:NUGET_HTTP_CACHE_PATH = Join-Path $scratch 'nuget-http-cache'
$env:DOTNET_SKIP_FIRST_TIME_EXPERIENCE = '1'
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_NOLOGO = '1'
$frameworkRows = [System.Collections.Generic.List[object]]::new()
foreach ($runtime in $runtimeRows) {
    $runtimePath = if ([string]$runtime.profile -ceq 'full') { $fullRuntime } else { $miniRuntime }
    foreach ($framework in @('net8.0','net10.0')) {
        $isolatedArtifacts = Join-Path $artifactsPath "$($runtime.profile)-$framework"
        $frameworkRows.Add((Invoke-NativeMutationFramework -Profile ([string]$runtime.profile) -Framework $framework -RuntimePath $runtimePath -ArtifactsPath $isolatedArtifacts -ResultsRoot $resultsPath -CaptureRoot $capturePath -DotnetPath $dotnet.Source -ProjectPath $project -WorkingDirectory $repo -TempPath $tmpPath -Timeout $TimeoutSeconds -WorkingSetLimit $MaxWorkingSetGrowthBytes))
        Write-Host "Measured $($runtime.profile)/${framework}: $($frameworkRows[$frameworkRows.Count - 1].failureClass)"
    }
}

$evidenceFullPath = Get-RelativeFullPath $OutputPath
$archiveFullPath = Get-RelativeFullPath $ExecutionArchivePath
foreach ($path in @($evidenceFullPath,$archiveFullPath)) { if (Test-Path -LiteralPath $path) { throw "Refusing to overwrite existing native mutation evidence: $path" } }
$archiveDirectory = Split-Path -Parent $archiveFullPath
New-Item -ItemType Directory -Force -Path $archiveDirectory | Out-Null
Compress-Archive -Path (Join-Path $capturePath '*') -DestinationPath $archiveFullPath -CompressionLevel Optimal
$archiveInfo = Get-Item -LiteralPath $archiveFullPath
$archiveHash = Get-Sha256 $archiveFullPath
$archive = [IO.Compression.ZipFile]::OpenRead($archiveFullPath)
try {
    $archiveEntries = @($archive.Entries | Sort-Object -Property FullName -CaseSensitive | ForEach-Object {
        $entry = $_
        $stream = $entry.Open()
        try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() }
        finally { $stream.Dispose() }
        [ordered]@{ name = $entry.FullName; bytes = [int64]$entry.Length; sha256 = $hash }
    })
}
finally { $archive.Dispose() }
$sourcePaths = @(
    'Directory.Build.props',
    'global.json',
    'src/OpenCvSharp/OpenCvSharp.csproj',
    'tests/OpenCvSharp.Tests/OpenCvSharp.Tests.csproj',
    'tests/OpenCvSharp.Tests/ImgCodecs/ImagePreflightTests.cs',
    'packaging/codec/image-preflight-mutation-corpus.json'
)
$sourceInputs = @($sourcePaths | ForEach-Object { [ordered]@{ path = $_; sha256 = Get-TextSha256 (Join-Path $repo ($_ -replace '/', [IO.Path]::DirectorySeparatorChar)) } })
$scriptPath = Join-Path $PSScriptRoot 'Measure-CodecNativeMutation51Evidence.ps1'
$verifierPath = Join-Path $PSScriptRoot 'Test-CodecNativeMutation51Evidence.ps1'
$classifications = [ordered]@{
    clean = @($frameworkRows | Where-Object failureClass -eq 'clean').Count
    oom = @($frameworkRows | Where-Object failureClass -eq 'oom').Count
    crash = @($frameworkRows | Where-Object failureClass -eq 'crash').Count
    hang = @($frameworkRows | Where-Object failureClass -eq 'hang').Count
    managedTestFailure = @($frameworkRows | Where-Object { [string]$_.failureClass -match '^managed-' -or [string]$_.failureClass -eq 'test-result-missing-or-incomplete' }).Count
    resourceLeak = @($frameworkRows | Where-Object failureClass -eq 'resource-leak').Count
}
$statusValue = if ($frameworkRows.Count -eq 4 -and $classifications.clean -eq 4) { 'verified' } else { 'failed' }
$evidence = [ordered]@{
    '$schema' = 'codec-native-mutation-5.1.0-evidence.schema.json'
    schemaVersion = 1
    status = $statusValue
    openCvVersion = '5.1.0'
    packageVersion = '5.1.0'
    sourceCommit = $sourceCommit
    corpusManifestSha256 = Get-TextSha256 $manifestPath
    testFilter = 'FullyQualifiedName~ImDecodeDeterministicMutationCorpusStaysWithinNativeBoundary'
    timeoutSeconds = $TimeoutSeconds
    maxWorkingSetGrowthBytes = $MaxWorkingSetGrowthBytes
    restoreSource = 'https://api.nuget.org/v3/index.json'
    nativeRuntimeRequired = $true
    runner = [ordered]@{
        os = [Runtime.InteropServices.RuntimeInformation]::OSDescription
        architecture = 'x64'
        dotnet = $sdkVersion
        configuration = 'Release'
    }
    sourceInputs = $sourceInputs
    tooling = [ordered]@{
        measureScriptSha256 = Get-TextSha256 $scriptPath
        verifierScriptSha256 = Get-TextSha256 $verifierPath
    }
    runtimePackages = @($runtimeRows)
    frameworks = @($frameworkRows)
    executionArchive = [ordered]@{
        path = [IO.Path]::GetRelativePath($repo, $archiveFullPath).Replace('\','/')
        bytes = [int64]$archiveInfo.Length
        sha256 = $archiveHash
        entries = $archiveEntries
    }
    classifications = $classifications
    limitations = @(
        'This is deterministic mutation testing over a fixed 14-format corpus, not coverage-guided native fuzzing.',
        'The native test applies at least 64 bounded decode mutations and restricts successful decoded dimensions to 64 by 64.',
        'The matrix covers only Windows x64 OpenCV 5.1.0 Full and Mini packages on net8.0 and net10.0.',
        'Sampled process-tree working-set growth and clean process exit do not prove absence of a long-lived native leak.'
    )
}
$manifestSchemaPath = Join-Path $repo 'packaging/codec/codec-native-mutation-5.1.0-evidence.schema.json'
if (-not (Test-Path -LiteralPath $manifestSchemaPath -PathType Leaf) -or -not (Test-Json -Json ($evidence | ConvertTo-Json -Depth 16) -SchemaFile $manifestSchemaPath -ErrorAction Stop)) {
    throw 'Measured native codec mutation evidence failed schema validation.'
}
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $evidenceFullPath) | Out-Null
[IO.File]::WriteAllText($evidenceFullPath, (($evidence | ConvertTo-Json -Depth 16) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
Write-Host "CODEC_NATIVE_MUTATION_51_MEASURED status=$statusValue source_commit=$sourceCommit profiles=full,mini frameworks=net8.0,net10.0 clean=$($classifications.clean) oom=$($classifications.oom) crash=$($classifications.crash) hang=$($classifications.hang) archive=$($evidence.executionArchive.path)"
if ($statusValue -ne 'verified') { throw 'Native codec mutation classification did not verify cleanly.' }
