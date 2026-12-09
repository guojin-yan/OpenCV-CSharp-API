function Get-ManagedPreflight51HistoricalSourceSet {
    param([string]$RepositoryRoot,[string[]]$Scopes)
    $python=Get-Command python3,python -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object {$_.Source -notmatch '[\\/]WindowsApps[\\/]'} | Select-Object -First 1
    $executable=if($null -ne $python){$python.Source}elseif($IsWindows){Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe'}
    if(-not $executable -or -not(Test-Path -LiteralPath $executable)){throw 'Python 3 is required for exact managed history.'}
    $json=& $executable (Join-Path $RepositoryRoot 'scripts/ManagedPreflight51History.py') --repository-root $RepositoryRoot --snapshot-scopes-json (ConvertTo-Json -InputObject $Scopes -Compress)
    if($LASTEXITCODE -ne 0){throw 'Unreviewed managed/native transition.'}
    $json|ConvertFrom-Json
}
