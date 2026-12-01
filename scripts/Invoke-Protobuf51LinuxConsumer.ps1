[CmdletBinding()]
param([string]$ConsumerRoot = '/consumer')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsLinux -or (& uname -m) -cne 'x86_64') { throw 'Native Linux x64 is required.' }
foreach ($tool in @('gcc', 'g++', 'clang', 'clang++', 'cc', 'c++', 'cmake', 'ninja')) {
    if (Get-Command $tool -ErrorAction SilentlyContinue) { throw "Compiler/build tool present: $tool" }
}
foreach ($path in @('/workspace', '/repo-input', '/upstream-input')) { if (Test-Path -LiteralPath $path) { throw "Producer path visible: $path" } }
if (@(Get-ChildItem Env: | Where-Object Name -Match '^OPENCV_|^OpenCvSharp|^LD_LIBRARY_PATH$|^LD_PRELOAD$|^LD_AUDIT$').Count) { throw 'Native loader overrides are forbidden.' }
function Hash([string]$Path) { (Get-FileHash -LiteralPath $Path).Hash.ToLowerInvariant() }
function FileRow([string]$Path, [string]$Root) { [ordered]@{ path = [IO.Path]::GetRelativePath($Root, $Path); bytes = (Get-Item -LiteralPath $Path).Length; sha256 = Hash $Path } }
function Save([string]$Path, [object]$Value) { [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 30) + "`n", [Text.UTF8Encoding]::new($false)) }
function Text([string]$Path, [string]$Value) { [IO.File]::WriteAllText($Path, $Value, [Text.UTF8Encoding]::new($false)) }
function Tool([string]$Executable, [string[]]$Arguments, [string]$Directory, [string]$Prefix) {
    $start = [Diagnostics.ProcessStartInfo]::new($Executable)
    $start.WorkingDirectory = $Directory; $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($start)
    $stdout = $process.StandardOutput.ReadToEndAsync(); $stderr = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(300000)) { $process.Kill($true); throw 'Package consumer timed out.' }
    Text "$Prefix.stdout.log" ($stdout.GetAwaiter().GetResult())
    Text "$Prefix.stderr.log" ($stderr.GetAwaiter().GetResult())
    $code = $process.ExitCode; $process.Dispose()
    if ($code -ne 0) { throw "Consumer command failed: $Prefix/$code" }
}
$os = @{}
foreach ($line in Get-Content /etc/os-release) { if ($line -match '^([A-Z_]+)=(.*)$') { $os[$Matches[1]] = $Matches[2].Trim('"') } }
$rid = "$($os.ID).$($os.VERSION_ID)-x64"
if ($rid -cnotin @('ubuntu.22.04-x64', 'debian.12-x64', 'ubuntu.24.04-x64')) { throw 'Unexpected consumer distro.' }
$root = (Resolve-Path -LiteralPath $ConsumerRoot).Path
$source = Join-Path $root 'source'; $feed = Join-Path $root 'feed'; $artifacts = Join-Path $root 'artifacts'
$manifest = Get-Content -LiteralPath (Join-Path $root 'packages.json') -Raw | ConvertFrom-Json
if ($manifest.packages.Count -ne 2 -or @(Get-ChildItem -LiteralPath $feed -File).Count -ne 3 -or $manifest.publicationAllowed) { throw 'Expected two local security candidates and one managed package.' }
foreach ($package in @($manifest.managed) + @($manifest.packages)) {
    $path = Join-Path $feed ([IO.Path]::GetFileName($package.path))
    if ((Get-Item -LiteralPath $path).Length -ne $package.bytes -or (Hash $path) -cne $package.sha256) { throw 'Feed package bytes drifted.' }
}
$runs = @()
foreach ($tfm in @('net8.0', 'net10.0')) {
    $toolchain = if ($tfm -ceq 'net8.0') { '/opt/dotnet8' } else { '/opt/dotnet10' }
    $runtime = if ($tfm -ceq 'net8.0') { '8.0.34' } else { '10.0.12' }
    $sdk = if ($tfm -ceq 'net8.0') { '8.0.428' } else { '10.0.401' }
    $env:DOTNET_ROOT = $toolchain; $env:DOTNET_MULTILEVEL_LOOKUP = '0'; $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $dotnet = "$toolchain/dotnet"
    foreach ($profile in @('full', 'mini')) {
        $candidate = @($manifest.packages | Where-Object profile -CEQ $profile)[0]
        if ($candidate.packageVersion -cnotmatch '^5\.1\.0-security\.[a-f0-9]{7}$') { throw 'Unexpected security candidate version.' }
        $run = Join-Path $root "runs/$tfm-$profile"; $resultDir = Join-Path $artifacts "$tfm-$profile"
        if (Test-Path -LiteralPath $run) { throw 'A fresh consumer project and cache are required.' }
        [void][IO.Directory]::CreateDirectory($run); [void][IO.Directory]::CreateDirectory($resultDir)
        $env:NUGET_PACKAGES = Join-Path $run 'nuget'
        $project = [IO.File]::ReadAllText((Join-Path $source 'consumer.csproj.in')).Replace('__TFM__', $tfm).Replace('__RUNTIME_VERSION__', $runtime).Replace('__RUNTIME_PACKAGE__', $candidate.packageId).Replace('__CANDIDATE_VERSION__', $candidate.packageVersion)
        Text (Join-Path $run 'Consumer.csproj') $project
        Text (Join-Path $run 'NuGet.Config') "<configuration><packageSources><clear/><add key=`"local`" value=`"$feed`" /></packageSources></configuration>`n"
        Text (Join-Path $run 'global.json') "{`"sdk`":{`"version`":`"$sdk`",`"rollForward`":`"disable`"}}`n"
        foreach ($name in @('Program.cs', 'identity-opset13.onnx.base64')) { Copy-Item -LiteralPath (Join-Path $source $name) -Destination $run }
        Tool $dotnet @('--version') $run (Join-Path $resultDir 'sdk')
        if ([IO.File]::ReadAllText((Join-Path $resultDir 'sdk.stdout.log')).Trim() -cne $sdk) { throw 'SDK selection drifted.' }
        Tool $dotnet @('restore', 'Consumer.csproj', '--configfile', 'NuGet.Config', '--no-cache') $run (Join-Path $resultDir 'restore')
        Tool $dotnet @('publish', 'Consumer.csproj', '--no-restore', '-c', 'Release', '-o', (Join-Path $run 'publish')) $run (Join-Path $resultDir 'publish')
        foreach ($name in @('restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log')) {
            if ([IO.File]::ReadAllText((Join-Path $resultDir $name)) -match '(?im)\bwarning\s+(?:[A-Z]+\d+|:)|\b(?:IL[23]\d{3}|NU\d{4})\b') { throw 'Unreviewed package consumer warning.' }
        }
        $publish = Join-Path $run 'publish'
        Tool $dotnet @((Join-Path $publish 'Consumer.dll'), $profile, $resultDir) $publish (Join-Path $resultDir 'execute')
        $result = Get-Content -LiteralPath (Join-Path $resultDir 'result.json') -Raw | ConvertFrom-Json
        if ($result.status -cne 'passed' -or $result.targetFramework -cne $tfm -or $result.runtimeVersion -cne $runtime) { throw 'Native package execution failed or used another framework.' }
        $native = @($candidate.entries | Where-Object path -Like 'runtimes/*')
        if (@(Get-ChildItem -LiteralPath $publish -File -Filter '*.so*').Count -ne $native.Count) { throw 'Published native closure drifted.' }
        foreach ($entry in $native) {
            $path = Join-Path $publish ([IO.Path]::GetFileName($entry.path))
            if ((Get-Item -LiteralPath $path).Length -ne $entry.bytes -or (Hash $path) -cne $entry.sha256) { throw 'Published native bytes differ from rebuilt package.' }
        }
        $restored = @()
        $packageRoot = Join-Path $env:NUGET_PACKAGES ($candidate.packageId.ToLowerInvariant() + '/' + $candidate.packageVersion)
        foreach ($entry in $candidate.entries | Where-Object { $_.path.StartsWith('runtimes/') -or $candidate.addedEntries -ccontains $_.path }) {
            $path = Join-Path $packageRoot $entry.path
            if ((Get-Item -LiteralPath $path).Length -ne $entry.bytes -or (Hash $path) -cne $entry.sha256) { throw 'Restored native/license/security metadata differs.' }
            $restored += $entry
        }
        foreach ($name in @('Consumer.csproj', 'NuGet.Config', 'global.json', 'Program.cs', 'identity-opset13.onnx.base64', 'obj/project.assets.json')) {
            $target = Join-Path $resultDir $name; [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            Copy-Item -LiteralPath (Join-Path $run $name) -Destination $target
        }
        $cache = @(Get-ChildItem -LiteralPath $env:NUGET_PACKAGES -Recurse -File -Filter '*.nupkg')
        if ($cache.Count -ne 2) { throw 'Restored package dependency closure differs.' }
        foreach ($package in @($manifest.managed, $candidate)) {
            $found = @($cache | Where-Object Name -IEQ ([IO.Path]::GetFileName($package.path)))
            if ($found.Count -ne 1 -or (Hash $found[0].FullName) -cne $package.sha256) { throw 'Restored archive differs.' }
        }
        $row = [ordered]@{ profile = $profile; targetFramework = $tfm; status = 'passed'; sdkVersion = $sdk; runtimeVersion = $runtime;
            packageId = $candidate.packageId; packageVersion = $candidate.packageVersion; packageSha256 = $candidate.sha256; warnings = 0; exitCode = 0;
            restoredEntries = $restored; publishedFiles = @(Get-ChildItem -LiteralPath $publish -File | Sort-Object Name | ForEach-Object { FileRow $_.FullName $publish });
            cacheArchives = @($cache | Sort-Object FullName | ForEach-Object { FileRow $_.FullName $env:NUGET_PACKAGES }) }
        Save (Join-Path $resultDir 'consumer.json') $row
        $runs += $row
        Write-Host "PROTOBUF_51_PACKAGE_CONSUMER_OK rid=$rid tfm=$tfm profile=$profile"
    }
}
Save (Join-Path $artifacts 'execution.json') ([ordered]@{ schemaVersion = 1; execution = 'local-linux-x64'; consumerRid = $rid; compilerAbsent = $true;
    producerPathsAbsent = $true; loaderOverridesAbsent = $true; publicationAllowed = $false; runs = $runs })
Write-Host "PROTOBUF_51_PACKAGE_CONSUMERS_OK rid=$rid runs=4"
