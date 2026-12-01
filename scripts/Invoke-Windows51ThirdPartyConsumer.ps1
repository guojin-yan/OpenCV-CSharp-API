[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PackageDirectory,
    [Parameter(Mandatory)][string]$ConsumerRoot,
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [string]$DotNetPath = 'C:\Program Files\dotnet\dotnet.exe',
    [string]$SdkVersion = '10.0.401',
    [string]$Net8Runtime = '8.0.31',
    [string]$Net10Runtime = '10.0.12'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
function Require([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Save([string]$Path, $Value) { [IO.File]::WriteAllText($Path, (($Value | ConvertTo-Json -Depth 35).Replace("`r`n", "`n") + "`n"), [Text.UTF8Encoding]::new($false)) }
function File-Record([string]$Path, [string]$Root) { [ordered]@{ path = [IO.Path]::GetRelativePath($Root, $Path).Replace('\', '/'); bytes = (Get-Item -LiteralPath $Path).Length; sha256 = Hash $Path } }
function Tool([string]$Executable, [string[]]$Arguments, [string]$Directory, [string]$Prefix) {
    $start = [Diagnostics.ProcessStartInfo]::new($Executable)
    $start.WorkingDirectory = $Directory; $start.UseShellExecute = $false; $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($start)
    $stdout = $process.StandardOutput.ReadToEndAsync(); $stderr = $process.StandardError.ReadToEndAsync()
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    while (-not $process.WaitForExit(30000)) {
        Write-Host "WINDOWS_51_NOTICES_CONSUMER_RUNNING step=$([IO.Path]::GetFileName($Prefix))"
        if ($elapsed.Elapsed.TotalSeconds -gt 600) { $process.Kill($true); throw 'Package consumer timeout.' }
    }
    $out = $stdout.GetAwaiter().GetResult(); $err = $stderr.GetAwaiter().GetResult()
    [IO.File]::WriteAllText("$Prefix.stdout.log", $out, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText("$Prefix.stderr.log", $err, [Text.UTF8Encoding]::new($false))
    $code = $process.ExitCode; $process.Dispose()
    if ($code -ne 0) { Write-Host ($out + $err); throw "Consumer command failed: $Prefix exit=$code" }
    return $out
}
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$packages = (Resolve-Path -LiteralPath $PackageDirectory).Path
$root = [IO.Path]::GetFullPath($ConsumerRoot)
Require ($IsWindows -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ceq 'X64' -and
    [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString() -ceq 'X64') 'Expected native Windows x64.'
Require (-not (Test-Path -LiteralPath $root) -and -not $root.StartsWith($repo + '\', [StringComparison]::OrdinalIgnoreCase)) 'Consumer needs a fresh directory outside the repository.'
Require (@(Get-ChildItem Env: | Where-Object Name -Match '^(OPENCV_|OpenCvSharp|LD_PRELOAD$|LD_LIBRARY_PATH$)').Count -eq 0) 'Native loader overrides are forbidden.'
$manifest = Get-Content -LiteralPath (Join-Path $packages 'packages.json') -Raw | ConvertFrom-Json
Require ($manifest.packages.Count -eq 2) 'Expected Full and Mini supplemented candidates.'
[IO.Directory]::CreateDirectory($root) | Out-Null
$feed = Join-Path $root 'feed'; [IO.Directory]::CreateDirectory($feed) | Out-Null
$feedRows = @($manifest.managed) + @($manifest.packages)
foreach ($row in $feedRows) {
    $path = Join-Path $repo $row.path
    Require ((Get-Item -LiteralPath $path).Length -eq $row.bytes -and (Hash $path) -ceq $row.sha256) 'Candidate feed bytes drifted.'
    Copy-Item -LiteralPath $path -Destination $feed
}
$env:DOTNET_ROOT = Split-Path -Parent $DotNetPath
$env:DOTNET_ROOT_X64 = $env:DOTNET_ROOT
$env:DOTNET_MULTILEVEL_LOOKUP = '0'; $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_ROLL_FORWARD = 'Disable'
$runs = @()
foreach ($profile in @('full', 'mini')) {
    $candidate = @($manifest.packages | Where-Object profile -CEQ $profile)[0]
    foreach ($tfm in @('net8.0', 'net10.0')) {
        $directory = Join-Path $root "$profile-$tfm"; [IO.Directory]::CreateDirectory($directory) | Out-Null
        $runtime = if ($tfm -ceq 'net8.0') { $Net8Runtime } else { $Net10Runtime }
        $project = [IO.File]::ReadAllText((Join-Path $repo 'tools/Windows51ThirdPartyPackageSmoke/consumer.csproj.in')).Replace('__TFM__', $tfm).Replace('__RUNTIME__', $runtime).Replace('__PACKAGE__', $candidate.packageId).Replace('__VERSION__', $candidate.packageVersion)
        [IO.File]::WriteAllText((Join-Path $directory 'Consumer.csproj'), $project, [Text.UTF8Encoding]::new($false))
        Copy-Item -LiteralPath (Join-Path $repo 'tools/HostedWindowsX64PackageSmoke/Program.cs') -Destination (Join-Path $directory 'Program.cs')
        Save (Join-Path $directory 'global.json') @{ sdk = @{ version = $SdkVersion; rollForward = 'disable' } }
        $escapedFeed = [Security.SecurityElement]::Escape($feed)
        $config = "<configuration><packageSources><clear/><add key=`"local`" value=`"$escapedFeed`"/><add key=`"nuget`" value=`"https://api.nuget.org/v3/index.json`"/></packageSources><packageSourceMapping><packageSource key=`"local`"><package pattern=`"JYPPX.*`"/></packageSource><packageSource key=`"nuget`"><package pattern=`"Microsoft.*`"/><package pattern=`"runtime.*`"/><package pattern=`"System.*`"/></packageSource></packageSourceMapping></configuration>"
        [IO.File]::WriteAllText((Join-Path $directory 'NuGet.Config'), $config, [Text.UTF8Encoding]::new($false))
        $env:NUGET_PACKAGES = Join-Path $directory 'nuget'
        $actualSdk = (Tool $DotNetPath @('--version') $directory (Join-Path $directory 'sdk')).Trim()
        Require ($actualSdk -ceq $SdkVersion) 'Actual consumer SDK differs from the pinned SDK.'
        [void](Tool $DotNetPath @('restore', 'Consumer.csproj', '--configfile', 'NuGet.Config', '--no-cache') $directory (Join-Path $directory 'restore'))
        $publish = Join-Path $directory 'publish'
        [void](Tool $DotNetPath @('publish', 'Consumer.csproj', '-c', 'Release', '--no-restore', '-o', $publish) $directory (Join-Path $directory 'publish'))
        foreach ($name in @('restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log')) {
            Require ([IO.File]::ReadAllText((Join-Path $directory $name)) -notmatch '(?im)\bwarning\s+(?:[A-Z]+\d+|:)|\b(?:IL[23]\d{3}|NU\d{4})\b') 'Unreviewed package consumer warning.'
        }
        $native = @($candidate.entries | Where-Object path -Like 'runtimes/*')
        $actualNative = @(Get-ChildItem -LiteralPath $publish -File | Where-Object Name -Match '^opencv_|^JYPPX\.OpenCV\.Native\.dll$')
        Require ($native.Count -eq $actualNative.Count) 'Published native file count differs.'
        foreach ($file in $native) {
            $path = Join-Path $publish ([IO.Path]::GetFileName($file.path))
            Require ((Get-Item -LiteralPath $path).Length -eq $file.bytes -and (Hash $path) -ceq $file.sha256) 'Published native bytes differ.'
        }
        $results = Join-Path $directory 'results'; [IO.Directory]::CreateDirectory($results) | Out-Null
        $output = Tool (Join-Path $publish 'Windows51ThirdPartyConsumer.exe') @($profile, $results, 'managed') $publish (Join-Path $directory 'execute')
        Require ($output.TrimEnd().EndsWith('HOSTED_WINDOWS_X64_51_SMOKE_OK') -and $output.Contains("runtimeVersion=$runtime") -and $output.Contains('pngPixelsExact=true') -and $output.Contains('videoFrames=3')) 'Actual supplemented package smoke failed.'
        $loaded = @($output -split '\r?\n' | Where-Object { $_.StartsWith('nativeLoaded=') })
        Require ($loaded.Count -eq $native.Count) 'Actual loaded native closure differs.'
        foreach ($line in $loaded) { Require ([IO.Path]::GetDirectoryName($line.Substring(13)).Equals($publish, [StringComparison]::OrdinalIgnoreCase)) 'Native library loaded outside consumer publish directory.' }
        $cache = @(Get-ChildItem -LiteralPath $env:NUGET_PACKAGES -Recurse -File -Filter '*.nupkg')
        foreach ($package in @($manifest.managed, $candidate)) {
            $found = @($cache | Where-Object Name -IEQ ([IO.Path]::GetFileName($package.path)))
            Require ($found.Count -eq 1 -and (Hash $found[0].FullName) -ceq $package.sha256) 'Restored package archive differs.'
        }
        $runtimeRoot = Join-Path $env:NUGET_PACKAGES ($candidate.packageId.ToLowerInvariant() + '/' + $candidate.packageVersion)
        $restored = @()
        foreach ($entry in $candidate.entries | Where-Object { $_.path.StartsWith('runtimes/') -or $candidate.addedEntries -ccontains $_.path }) {
            $path = Join-Path $runtimeRoot $entry.path
            Require ((Get-Item -LiteralPath $path).Length -eq $entry.bytes -and (Hash $path) -ceq $entry.sha256) 'Restored notice/native entry differs.'
            $restored += File-Record $path $runtimeRoot
        }
        $retainedNames = @('Consumer.csproj', 'Program.cs', 'NuGet.Config', 'global.json', 'obj/project.assets.json', 'sdk.stdout.log', 'sdk.stderr.log',
            'restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log', 'execute.stdout.log', 'execute.stderr.log',
            'results/two-pixels.png', 'results/three-frames.avi')
        $row = [ordered]@{ profile = $profile; targetFramework = $tfm; status = 'passed'; sdkVersion = $actualSdk; runtimeVersion = $runtime
            packageId = $candidate.packageId; packageVersion = $candidate.packageVersion; packageSha256 = $candidate.sha256
            warnings = 0; exitCode = 0; hosted = $false; workingDirectory = $directory; restoredEntries = $restored
            retainedFiles = @($retainedNames | ForEach-Object { File-Record (Join-Path $directory $_) $root })
            publishedFiles = @(Get-ChildItem -LiteralPath $publish -File | Sort-Object Name | ForEach-Object { File-Record $_.FullName $publish })
            cacheArchives = @($cache | ForEach-Object { File-Record $_.FullName $env:NUGET_PACKAGES }) }
        Save (Join-Path $directory 'consumer.json') $row
        $runs += $row
        Write-Host "WINDOWS_51_NOTICES_CONSUMER_OK profile=$profile tfm=$tfm native=$($native.Count) notices_restored=true"
    }
}
Save (Join-Path $root 'execution.json') ([ordered]@{ schemaVersion = 1; execution = 'local-windows-x64'; consumerRoot = $root
    osDescription = [Runtime.InteropServices.RuntimeInformation]::OSDescription; processArchitecture = 'X64'; sdkInstalled = $true
    producerIsolationClaimed = $false; loaderOverridesAbsent = $true; runs = $runs; publicationAllowed = $false })
Write-Host 'WINDOWS_51_NOTICES_CONSUMERS_OK runs=4 publication=false'
