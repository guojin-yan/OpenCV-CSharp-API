param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo=(Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $repo 'scripts/HistoricalBuild51.Common.ps1')
$manifestRel='packaging/release/opencv-5.1.0-libpng-default-flow-evolution.json'
$manifest=Get-Content (Join-Path $repo $manifestRel) -Raw|ConvertFrom-Json
$negative=0
function Reject([scriptblock]$Operation){
    $rejected=$false
    try{$null=& $Operation}catch{$rejected=$true}
    if(-not $rejected){throw 'Unreviewed historical libpng input accepted.'}
    $script:negative++
}
foreach($entry in $manifest.changedInputs){
    $current=[IO.File]::ReadAllText((Join-Path $repo $entry.path))
    $before=Read-Historical51GitText $repo $manifest.baselineCommit $entry.path
    $projected=ConvertTo-LibPng51PreviousBuildText $repo $entry.path $current
    if((Get-Historical51TextHash $projected) -cne (Get-Historical51TextHash $before)){throw 'Exact predecessor projection failed.'}
    Assert-Reviewed51HistoricalText $repo $entry.path $before
    Reject{ConvertTo-LibPng51PreviousBuildText $repo $entry.path ($current+'# forged current script')}
    Reject{Assert-Reviewed51HistoricalText $repo $entry.path ($before+'# forged original script')}
}
$native='src/OpenCvSharp.Native/CMakeLists.txt'
$nativeBefore=Read-Historical51GitText $repo $manifest.baselineCommit $native
Reject{Assert-Reviewed51HistoricalText $repo $native ($nativeBefore+'# forged native source')}
$root=Join-Path ([IO.Path]::GetTempPath()) ('opencv-libpng-history-'+[Guid]::NewGuid().ToString('N'))
function Put([string]$Name,[string]$Text){
    $path=Join-Path $root $Name
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path,$Text,[Text.UTF8Encoding]::new($false))
}
try{
    & git clone --shared --no-checkout --quiet -- $repo $root
    if($LASTEXITCODE -ne 0){throw 'Cannot create isolated history fixture.'}
    $target=[string]$manifest.changedInputs[0].path
    $current=[IO.File]::ReadAllText((Join-Path $repo $target))
    $before=Read-Historical51GitText $repo $manifest.baselineCommit $target
    $original=[IO.File]::ReadAllText((Join-Path $repo $manifestRel))
    Put $target $current
    Put $manifestRel $original
    if((Get-Historical51TextHash (ConvertTo-LibPng51PreviousBuildText $root $target $current)) -cne (Get-Historical51TextHash $before)){throw 'Isolated exact projection failed.'}
    foreach($mutation in @(
        {param($m)$m.baselineCommit='0'*40},
        {param($m)$m.historicalBinariesRemediated=$true},
        {param($m)$m.publicationAllowed=$true},
        {param($m)$m.changedInputs[0].currentCanonicalSha256='0'*64},
        {param($m)$m.changedInputs[0].previousCanonicalSha256='0'*64},
        {param($m)$m.changedInputs=@($m.changedInputs|Select-Object -Skip 1)},
        {param($m)$m.changedInputs+=@($m.changedInputs[0])},
        {param($m)$m.changedInputs[0].path='src/OpenCvSharp.Native/CMakeLists.txt'}
    )){
        $changed=$original|ConvertFrom-Json
        & $mutation $changed
        Put $manifestRel ($changed|ConvertTo-Json -Depth 8)
        Reject{ConvertTo-LibPng51PreviousBuildText $root $target $current}
    }
    Write-Host "LIBPNG_51_DEFAULT_HISTORY_OK exact_scripts=$(@($manifest.changedInputs).Count) negative_fixtures=$negative native_source_exemption=false historical_packages_remediated=false"
}
finally{
    $resolved=[IO.Path]::GetFullPath($root)
    $parent=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
    if(-not $resolved.StartsWith($parent,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolved) -notmatch '^opencv-libpng-history-[a-f0-9]{32}$'){throw 'Unsafe history fixture cleanup.'}
    if(Test-Path -LiteralPath $resolved){Remove-Item -LiteralPath $resolved -Recurse -Force}
}
