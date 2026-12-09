# Old build evidence describes its executed inputs, not a new run of today's
# producer. Only the exact reviewed default-patch-flow transition may differ.
function ConvertTo-Historical51CanonicalText([string]$Text) {
    $Text.Replace("`r`n", "`n").Replace("`r", "`n")
}
function Get-Historical51TextHash([string]$Text) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes((ConvertTo-Historical51CanonicalText $Text)))).ToLowerInvariant()
}
function Read-Historical51GitText([string]$RepositoryRoot, [string]$Revision, [string]$Path) {
    if ($Revision -cnotmatch '^[a-f0-9]{40}$' -or $Path -match '(^|/)\.\.?(/|$)|[:\\]' -or [IO.Path]::IsPathRooted($Path)) {
        throw 'Unsafe historical source identity.'
    }
    $start = [Diagnostics.ProcessStartInfo]::new('git')
    $start.UseShellExecute = $false; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    foreach ($arg in @('-C', $RepositoryRoot, 'show', "${Revision}:$Path")) { [void]$start.ArgumentList.Add($arg) }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $text = $process.StandardOutput.ReadToEnd(); $errorText = $process.StandardError.ReadToEnd(); $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "Historical Git input is missing: $Path ($errorText)" }
        return $text
    }
    finally { $process.Dispose() }
}
function Get-Historical51Transition([string]$RepositoryRoot, [string]$Path) {
    $manifest = Get-Content -LiteralPath (Join-Path $RepositoryRoot 'packaging/release/opencv-5.1.0-default-patch-flow-evolution.json') -Raw | ConvertFrom-Json
    if ($manifest.schemaVersion -ne 1 -or $manifest.baselineCommit -cne '578fd39d0e2f5089462f5b53b5b75d9b020c3929' -or
        $manifest.historicalBinariesRemediated -or $manifest.freshHostedBuildClaimed) { throw 'Historical build transition boundary drifted.' }
    $entries = @($manifest.changedInputs | Where-Object path -CEQ $Path)
    if ($entries.Count -gt 1) { throw "Duplicate historical build transition: $Path" }
    if ($entries.Count -eq 0) { return $null }
    if ($Path -notmatch '^scripts/[A-Za-z0-9.-]+\.(?:ps1|py)$' -and
        $Path -cne 'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch') {
        throw "Historical build transition cannot exempt native, managed or package inputs: $Path"
    }
    $entry = $entries[0]
    $current = [IO.File]::ReadAllText((Join-Path $RepositoryRoot $Path))
    $current = ConvertTo-LibPng51PreviousBuildText $RepositoryRoot $Path $current
    $before = Read-Historical51GitText $RepositoryRoot $manifest.baselineCommit $Path
    if ((Get-Historical51TextHash $current) -cne $entry.currentCanonicalSha256 -or
        (Get-Historical51TextHash $before) -cne $entry.baselineCanonicalSha256) {
        throw "Unreviewed current or baseline build input: $Path"
    }
    [pscustomobject]@{ Before = $before; Current = $current }
}
function Get-Reviewed51HistoricalText([string]$RepositoryRoot, [string]$Path) {
    $transition = Get-Historical51Transition $RepositoryRoot $Path
    if ($null -ne $transition) { return $transition.Before }
    [IO.File]::ReadAllText((Join-Path $RepositoryRoot $Path))
}
function Assert-Reviewed51HistoricalText([string]$RepositoryRoot, [string]$Path, [string]$ExecutedText) {
    $current = [IO.File]::ReadAllText((Join-Path $RepositoryRoot $Path))
    $executed = (ConvertTo-Historical51CanonicalText $ExecutedText).TrimEnd() + "`n"
    if (((ConvertTo-Historical51CanonicalText $current).TrimEnd() + "`n") -ceq $executed) { return }
    $previous = ConvertTo-LibPng51PreviousBuildText $RepositoryRoot $Path $current
    if (((ConvertTo-Historical51CanonicalText $previous).TrimEnd() + "`n") -ceq $executed) { return }
    $transition = Get-Historical51Transition $RepositoryRoot $Path
    if ($null -eq $transition -or
        ((ConvertTo-Historical51CanonicalText $transition.Before).TrimEnd() + "`n") -cne $executed) {
        throw "Current source differs from the executed build without an exact reviewed transition: $Path"
    }
}
function Assert-Reviewed51HistoricalScope([string]$RepositoryRoot, [string]$Revision, [string[]]$Scopes) {
    & git -C $RepositoryRoot merge-base --is-ancestor $Revision HEAD 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'Historical build source is not an ancestor of HEAD.' }
    $changed = @(& git -C $RepositoryRoot diff --name-only $Revision -- @Scopes)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot compare historical build scope.' }
    $untracked = @(& git -C $RepositoryRoot ls-files --others --exclude-standard -- @Scopes)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot enumerate historical build scope.' }
    foreach ($path in @($changed + $untracked | Sort-Object -Unique)) {
        if ($path -ceq 'packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch') {
            if ((Get-FileHash -LiteralPath (Join-Path $RepositoryRoot $path)).Hash.ToLowerInvariant() -cne 'd43e95a5478bdc07e4e4d02f4baea2d4a0655810caecf5e0bfe797084b23ac50') { throw 'Unreviewed added libpng source patch.' }
            continue
        }
        if ($path -ceq 'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch') {
            # This reviewed addition did not exist in old packages. Its presence
            # must never turn an old binary into a remediated build claim.
            $transition = Get-Historical51Transition $RepositoryRoot $path
            if ($null -eq $transition) { throw 'The added Protobuf patch is not bound.' }
            continue
        }
        $executed = Read-Historical51GitText $RepositoryRoot $Revision $path
        Assert-Reviewed51HistoricalText $RepositoryRoot $path $executed
    }
}
function Get-Reviewed51HistoricalSourceRows([string]$RepositoryRoot, [string[]]$Paths) {
    $orderedPaths = [string[]]@($Paths)
    [Array]::Sort($orderedPaths, [StringComparer]::Ordinal)
    foreach ($path in $orderedPaths) {
        $bytes = if ($path.EndsWith('.jpg')) { [IO.File]::ReadAllBytes((Join-Path $RepositoryRoot $path)) }
            else { [Text.Encoding]::UTF8.GetBytes((ConvertTo-Historical51CanonicalText (Get-Reviewed51HistoricalText $RepositoryRoot $path)).TrimEnd() + "`n") }
        [ordered]@{ path = $path; bytes = $bytes.Length;
            sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
    }
}
. (Join-Path $PSScriptRoot 'LibPng51DefaultHistory.Common.ps1')
