param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'RuntimeInput51History.Common.ps1')
$current = [IO.File]::ReadAllText((Join-Path $RepositoryRoot '.github/workflows/runtime-input.yml')).Replace("`r`n", "`n")
$rejected = 0
foreach ($scope in @(
    @{ Jobs = @() },
    @{ Jobs = @('produce') },
    @{ Jobs = @('produce-container') },
    @{ Jobs = @('produce', 'produce-container') }
)) {
    # The actual historical commits and their entire hashes are checked by each
    # receipt guard. Here exercise the comparison used by all four guards.
    $historical = $current.Replace('            10.0.401', '            10.0.x')
    Assert-51RuntimeInputHistory $current $historical $scope.Jobs
    $android = $historical.Replace('    timeout-minutes: 150', '    timeout-minutes: 149')
    Assert-51RuntimeInputHistory $current $android $scope.Jobs
    $mutations = @(
        $current.Replace('            10.0.401', '            10.0.402'),
        $current.Replace('            10.0.401', '            10.0.x'),
        $current.Replace('            9.0.316', '            9.0.999'),
        $current.Replace('  produce-android:', '  renamed-android:'),
        $current.Replace('  produce-android:', "  produce-android:`n  produce-android:"),
        $current.Replace('  produce-windows:', "  unexpected-job:`n    runs-on: ubuntu-latest`n  produce-windows:"),
        $current.Replace('contents: read', 'contents: write'),
        $current.Replace('  produce-windows:', "  produce-windows:`n    timeout-minutes: 999")
    )
    foreach ($mutated in $mutations) {
        if ($mutated -ceq $current) { throw 'History negative control did not change its input.' }
        $failed = $false
        try { Assert-51RuntimeInputHistory $mutated $historical $scope.Jobs } catch { $failed = $true }
        if (-not $failed) { throw 'History comparison accepted unrelated workflow or SDK drift.' }
        $rejected++
    }
}
# ELF audit/NEEDED changes must never be hidden by the independent Android job.
foreach ($token in @('Audit generic Linux preview ELF dependency policy', 'direct_opencv_dependencies=')) {
    if (-not $current.Contains($token)) { throw 'Measured ELF control input is missing.' }
    $failed = $false
    try { Assert-51RuntimeInputHistory $current.Replace($token, $token + 'DRIFT') $current } catch { $failed = $true }
    if (-not $failed) { throw 'History comparison accepted a changed Linux ELF audit.' }
    $rejected++
}
Write-Host "Runtime-input historical scope passed: 4 receipt scopes, $rejected rejected mutations; historical execution remains historical."
