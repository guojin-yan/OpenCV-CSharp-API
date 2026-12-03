param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$workflow = [IO.File]::ReadAllText((Join-Path $RepositoryRoot '.github/workflows/runtime-input.yml')).Replace("`r`n", "`n")
$match = [regex]::Match($workflow, '(?ms)^      - name: Verify pinned Android SDK and NDK\n.*?^        run: \|\n(?<body>.*?)(?=^      - name:)')
if (-not $match.Success) { throw 'Actual Android toolchain setup step is missing.' }
$body = ($match.Groups['body'].Value -replace '(?m)^ {10}', '').Replace('${{ matrix.rid }}', 'android-x64').Replace('${{ matrix.abi }}', 'x86_64')
$script = [scriptblock]::Create($body)
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('android51-ndk-fixture-' + [Guid]::NewGuid().ToString('N'))
$saved = @{ ANDROID_HOME = $env:ANDROID_HOME; GITHUB_ENV = $env:GITHUB_ENV }
$script:installCalls = 0
$script:installMode = 'success'
function dotnet { '10.0.401' }
function timeout {
    param($Limit, $Command, $Operation, $Component)
    if ($Limit -cne '20m' -or $Command -cne (Join-Path $env:ANDROID_HOME 'cmdline-tools/latest/bin/sdkmanager') -or
        $Operation -cne '--install' -or $Component -cne 'ndk;28.2.13676358') { throw 'NDK installation was not exact and bounded.' }
    $script:installCalls++
    $global:LASTEXITCODE = 1
    if ($script:installMode -ceq 'failure') { return }
    $ndk = Join-Path $env:ANDROID_HOME 'ndk/28.2.13676358'
    [void][IO.Directory]::CreateDirectory((Join-Path $ndk 'build/cmake'))
    $version = if ($script:installMode -ceq 'wrong-version') { '29.0.0' } else { '28.2.13676358' }
    [IO.File]::WriteAllText((Join-Path $ndk 'source.properties'), "Pkg.Revision = $version`n")
    if ($script:installMode -cne 'missing-toolchain') { [IO.File]::WriteAllText((Join-Path $ndk 'build/cmake/android.toolchain.cmake'), '# fixture') }
    $global:LASTEXITCODE = 0
}
$cases = 0
try {
    foreach ($mode in @('success', 'failure', 'wrong-version', 'missing-toolchain', 'missing-sdkmanager', 'missing-adb')) {
        $env:ANDROID_HOME = Join-Path $fixture $mode
        $env:GITHUB_ENV = Join-Path $env:ANDROID_HOME 'github-env'
        foreach ($relative in @('cmdline-tools/latest/bin', 'platform-tools')) { [void][IO.Directory]::CreateDirectory((Join-Path $env:ANDROID_HOME $relative)) }
        if ($mode -cne 'missing-sdkmanager') { [IO.File]::WriteAllText((Join-Path $env:ANDROID_HOME 'cmdline-tools/latest/bin/sdkmanager'), '# fixture') }
        if ($mode -cne 'missing-adb') { [IO.File]::WriteAllText((Join-Path $env:ANDROID_HOME 'platform-tools/adb'), '# fixture') }
        $script:installCalls = 0; $script:installMode = $mode
        $rejected = $false
        try { & $script } catch { $rejected = $true }
        if ($mode -ceq 'success') {
            if ($rejected -or $script:installCalls -ne 1 -or -not (Test-Path $env:GITHUB_ENV)) { throw 'Absent NDK was not installed and checked.' }
            & $script
            if ($script:installCalls -ne 1) { throw 'Existing verified NDK was unnecessarily reinstalled.' }
            $cases++
        } elseif (-not $rejected) { throw "Invalid NDK setup was accepted: $mode" }
        $cases++
    }
    Write-Host "ANDROID_51_NDK_SETUP_OK actual_workflow_step=true fixture_cases=$cases real_ndk_download=false"
}
finally {
    $env:ANDROID_HOME = $saved.ANDROID_HOME; $env:GITHUB_ENV = $saved.GITHUB_ENV
    $full = [IO.Path]::GetFullPath($fixture)
    $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($parent, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -notmatch '^android51-ndk-fixture-[a-f0-9]{32}$') { throw 'Unsafe Android fixture cleanup.' }
    if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
}
