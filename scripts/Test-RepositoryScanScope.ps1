param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
. (Join-Path $repo 'scripts/RepositoryScan.Common.ps1')
$pwsh = (Get-Command pwsh -ErrorAction Stop).Source
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('opencv-scan-scope-' + [Guid]::NewGuid().ToString('N'))
$checks = 0
$negative = 0
function Require([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:checks++
}
function Put([string]$Relative, [string]$Text, [Text.Encoding]$Encoding = [Text.UTF8Encoding]::new($false)) {
    $path = Join-Path $fixture $Relative
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path, $Text, $Encoding)
    return $path
}
function Archive([string]$Relative, [string]$Text = '') {
    $path = Join-Path $fixture $Relative
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $zip = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        if ($Text) {
            $entry = $zip.CreateEntry('retained.txt', [IO.Compression.CompressionLevel]::NoCompression)
            $writer = [IO.StreamWriter]::new($entry.Open(), [Text.UTF8Encoding]::new($false))
            try { $writer.Write($Text) } finally { $writer.Dispose() }
        }
    }
    finally { $zip.Dispose() }
    return $path
}
function Invoke-NamingFixture([string]$Name, [bool]$Pass) {
    $parameter = if ($Name -ceq 'VersionNeutralNaming') { '-RepoRoot' } else { '-RepositoryRoot' }
    $output = & $pwsh -NoProfile -File (Join-Path $repo "scripts/Test-$Name.ps1") $parameter $fixture 2>&1 | Out-String
    $code = $LASTEXITCODE
    $title = if ($Name -ceq 'VersionNeutralNaming') { 'Version-neutral naming' } else { 'Consumer-facing naming' }
    Require (($code -eq 0) -eq $Pass) "Unexpected $Name fixture exit: $code`n$output"
    Require ($output.Contains("$title guard $(if ($Pass) { 'passed' } else { 'failed' })")) "The fixture failed outside its naming assertion: $output"
    if (-not $Pass) { $script:negative++ }
}
try {
    [void][IO.Directory]::CreateDirectory($fixture)
    $null = Put 'docs/neutral.md' 'current package documentation'
    & git -C $fixture init --quiet
    Require ($LASTEXITCODE -eq 0) 'Cannot create isolated consumer-facing Git fixture.'
    & git -C $fixture add -- docs/neutral.md
    Require ($LASTEXITCODE -eq 0) 'Cannot stage the tracked consumer fixture.'
    $retired = 'Open' + 'Cv5Sharp'
    $leak = "`nusing $retired.Core;`n"
    $null = Put '.gitignore' "build/`ndocs/ignored-source.cs`n"
    $null = Put 'build/generated.cs' $leak
    # Archive payloads are historical bytes, not executable repository text.
    # Paths are still subject to the existing version-neutral path rules.
    foreach ($extension in @('.zip', '.nupkg', '.snupkg')) {
        $path = Archive ("docs/retained$extension") $leak
        Require (Test-RepositoryScanArchive $path) 'A valid evidence container was decoded as text.'
    }
    $empty = Archive 'docs/empty.zip'
    Require (Test-RepositoryScanArchive $empty) 'An empty valid ZIP was not recognized.'
    Invoke-NamingFixture VersionNeutralNaming $true
    Invoke-NamingFixture ConsumerFacingNaming $true

    foreach ($case in @(
        @{ Path = 'docs/disguised.zip'; Text = $leak; Encoding = [Text.UTF8Encoding]::new($false) },
        @{ Path = 'docs/disguised.nupkg'; Text = $leak; Encoding = [Text.UTF8Encoding]::new($true) },
        @{ Path = 'docs/disguised.snupkg'; Text = $leak; Encoding = [Text.UTF8Encoding]::new($false) },
        @{ Path = 'docs/utf16.zip'; Text = $leak; Encoding = [Text.Encoding]::Unicode },
        @{ Path = 'docs/forged.zip'; Text = "PK$([char]3)$([char]4)$leak"; Encoding = [Text.UTF8Encoding]::new($false) },
        @{ Path = 'docs/untracked.fixture'; Text = $leak; Encoding = [Text.UTF8Encoding]::new($false) },
        @{ Path = 'docs/untracked [space].fixture'; Text = $leak; Encoding = [Text.UTF8Encoding]::new($false) },
        @{ Path = 'docs/未跟踪.fixture'; Text = $leak; Encoding = [Text.UTF8Encoding]::new($false) },
        @{ Path = 'docs/source.cs'; Text = $leak; Encoding = [Text.UTF8Encoding]::new($false) }
    )) {
        $path = Put $case.Path $case.Text $case.Encoding
        Require (-not (Test-RepositoryScanArchive $path)) 'Text or a forged ZIP header bypassed content validation.'
        Invoke-NamingFixture VersionNeutralNaming $false
        Invoke-NamingFixture ConsumerFacingNaming $false
        Remove-Item -LiteralPath $path -ErrorAction Stop
    }
    foreach ($extension in @('.cs', '.md', '.unknown')) {
        $path = Archive ("docs/container$extension") $leak
        Require (-not (Test-RepositoryScanArchive $path)) 'A ZIP signature bypassed a source/document extension.'
        Invoke-NamingFixture VersionNeutralNaming $false
        Invoke-NamingFixture ConsumerFacingNaming $false
        Remove-Item -LiteralPath $path -ErrorAction Stop
    }
    $path = Archive ("docs/$retired.fixture.zip") 'neutral historical payload'
    Invoke-NamingFixture VersionNeutralNaming $false
    Remove-Item -LiteralPath $path -ErrorAction Stop

    $path = Put 'docs/ignored-source.cs' $leak
    & git -C $fixture add --force -- docs/ignored-source.cs
    Require ($LASTEXITCODE -eq 0) 'Cannot create the tracked file matching an ignore rule.'
    Invoke-NamingFixture VersionNeutralNaming $false
    Invoke-NamingFixture ConsumerFacingNaming $false
    & git -C $fixture rm --cached --quiet -- docs/ignored-source.cs
    Require ($LASTEXITCODE -eq 0) 'Cannot remove the isolated tracked mutation.'
    Remove-Item -LiteralPath $path -ErrorAction Stop

    $expected = @('source/active.csproj', 'source/upper.CSPROJ', 'source/.hidden.props', 'source/a.targets',
        'source/package.nuspec', 'source/thirdparty/dependency.props', 'source/untracked [space].props') | Sort-Object
    foreach ($name in $expected) { $null = Put $name '<Project />' }
    foreach ($name in @('.git', 'bin', 'obj', 'artifacts', 'packages', 'BIN')) {
        $null = Put ("source/$name/deep/poison.csproj") '<Project><PackageId>forbidden output</PackageId></Project>'
    }
    $null = Put 'source/extension.csproj.txt' 'not project metadata'
    $actual = @(Get-RepositoryMetadataFiles $fixture | ForEach-Object { [IO.Path]::GetRelativePath($fixture, $_.FullName).Replace('\', '/') } | Sort-Object)
    Require (($actual -join '|') -ceq ($expected -join '|')) 'Metadata traversal lost active files or descended into ignored output directories.'
    $projects = @(Get-RepositoryMetadataFiles $fixture -Extensions @('.csproj'))
    Require ($projects.Count -eq 2) 'The runtime project extension filter drifted.'
    # Compare with an independent explicit file inventory, not another walker.
    Require (@($expected | Where-Object { -not [IO.File]::Exists((Join-Path $fixture $_)) }).Count -eq 0) 'An expected fixture input is missing.'
    Write-Host "REPOSITORY_SCAN_SCOPE_OK assertions=$checks naming_negative_fixtures=$negative archive_formats=3 text_encodings=3 active_metadata=$($expected.Count) ignored_directories=6"
}
finally {
    $resolved = [IO.Path]::GetFullPath($fixture)
    $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if (-not $resolved.StartsWith($parent, [StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($resolved) -notmatch '^opencv-scan-scope-[0-9a-f]{32}$') { throw 'Unexpected fixture cleanup target.' }
    if (Test-Path -LiteralPath $resolved) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
