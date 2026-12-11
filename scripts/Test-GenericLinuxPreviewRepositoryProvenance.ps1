param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$errors = $null; $tokens = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'scripts/New-GenericLinuxPreviewPackage.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw 'Generic Linux packer has parse errors.' }
foreach ($name in @('Get-GenericLinuxPreviewSourceCommit', 'Assert-GenericLinuxPreviewPackageRepository')) {
    $functions = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name }, $true))
    if ($functions.Count -ne 1) { throw "Required production function missing or ambiguous: $name" }
    Set-Item -Path "function:$name" -Value $functions[0].Body.GetScriptBlock()
}
$temporaryRoot = Join-Path ([IO.Path]::GetTempPath()) ('opencv-linux-repository-provenance-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temporaryRoot | Out-Null
$script:rejected = 0
function Assert-Rejected([string]$Name, [scriptblock]$Action) {
    $failed = $false
    try { & $Action } catch { $failed = $true }
    if (-not $failed) { throw "Generic Linux repository provenance accepted fixture: $Name" }
    $script:rejected++
}
function Write-TestPackage([string]$Name, [string]$Xml, [switch]$Duplicate) {
    $path = Join-Path $temporaryRoot ($Name + '.nupkg')
    $zip = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($entryName in $(if ($Duplicate) { @('a.nuspec', 'b.nuspec') } else { @('runtime.nuspec') })) {
            $stream = $zip.CreateEntry($entryName).Open()
            try { $bytes = [Text.Encoding]::UTF8.GetBytes($Xml); $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        }
    } finally { $zip.Dispose() }
    return $path
}
try {
    $gitRoot = Join-Path $temporaryRoot 'source'
    New-Item -ItemType Directory -Path $gitRoot | Out-Null
    Assert-Rejected 'non-repository' { Get-GenericLinuxPreviewSourceCommit -RepositoryRoot $gitRoot }
    & git -C $gitRoot init --quiet
    if ($LASTEXITCODE -ne 0) { throw 'Provenance fixture Git initialization failed.' }
    Assert-Rejected 'unborn HEAD' { Get-GenericLinuxPreviewSourceCommit -RepositoryRoot $gitRoot }
    [IO.File]::WriteAllText((Join-Path $gitRoot 'input.txt'), 'repository provenance fixture')
    & git -C $gitRoot add -- input.txt
    if ($LASTEXITCODE -ne 0) { throw 'Provenance fixture staging failed.' }
    & git -C $gitRoot -c user.name=ProvenanceFixture -c user.email=fixture@example.invalid commit --quiet -m 'Create local provenance fixture'
    if ($LASTEXITCODE -ne 0) { throw 'Provenance fixture commit failed.' }
    $commit = Get-GenericLinuxPreviewSourceCommit -RepositoryRoot $gitRoot
    $nestedRoot = Join-Path $gitRoot 'nested'
    New-Item -ItemType Directory -Path $nestedRoot | Out-Null
    Assert-Rejected 'nested directory inheriting parent HEAD' { Get-GenericLinuxPreviewSourceCommit -RepositoryRoot $nestedRoot }
    if ($commit -cnotmatch '^[0-9a-f]{40}$' -or $commit -ceq (Get-GenericLinuxPreviewSourceCommit -RepositoryRoot $repo)) { throw 'Source commit must come from the requested repository, independently of the current working directory.' }
    $xml = "<package xmlns='http://schemas.microsoft.com/packaging/2012/06/nuspec.xsd'><metadata><repository type='git' url='https://github.com/guojin-yan/OpenCV-CSharp-API' commit='$commit'/></metadata></package>"
    $positive = Write-TestPackage 'positive' $xml
    Assert-GenericLinuxPreviewPackageRepository -PackagePath $positive -SourceCommit $commit
    $fixtures = [ordered]@{
        'missing commit' = $xml.Replace(" commit='$commit'", '')
        'wrong commit' = $xml.Replace($commit, ('0' * 40))
        'abbreviated commit' = $xml.Replace($commit, $commit.Substring(0, 7))
        'uppercase commit' = $xml.Replace($commit, $commit.ToUpperInvariant())
        'missing repository' = '<package><metadata/></package>'
        'missing URL' = $xml.Replace(" url='https://github.com/guojin-yan/OpenCV-CSharp-API'", '')
        'wrong repository' = $xml.Replace('guojin-yan', 'unrelated')
        'wrong repository type' = $xml.Replace("type='git'", "type='svn'")
        'duplicate repository' = $xml.Replace('</metadata>', "<repository type='git' url='https://github.com/guojin-yan/OpenCV-CSharp-API' commit='$commit'/></metadata>")
        'malformed XML' = '<package><metadata>'
        'DTD' = "<!DOCTYPE package [<!ENTITY marker 'forbidden'>]>" + $xml.Replace('</metadata>', '&marker;</metadata>')
        'oversized nuspec' = $xml + (' ' * 1MB)
    }
    $index = 0
    foreach ($fixture in $fixtures.GetEnumerator()) {
        $path = Write-TestPackage ('negative-' + $index++) $fixture.Value
        Assert-Rejected $fixture.Key { Assert-GenericLinuxPreviewPackageRepository -PackagePath $path -SourceCommit $commit }
    }
    $duplicate = Write-TestPackage 'duplicate-nuspec' $xml -Duplicate
    Assert-Rejected 'duplicate nuspec' { Assert-GenericLinuxPreviewPackageRepository -PackagePath $duplicate -SourceCommit $commit }
    $empty = Write-TestPackage 'empty-nuspec' ''
    Assert-Rejected 'empty nuspec' { Assert-GenericLinuxPreviewPackageRepository -PackagePath $empty -SourceCommit $commit }
    Assert-Rejected 'missing package' { Assert-GenericLinuxPreviewPackageRepository -PackagePath (Join-Path $temporaryRoot 'absent.nupkg') -SourceCommit $commit }
    Write-Host "GENERIC_LINUX_REPOSITORY_PROVENANCE_OK negatives=$script:rejected source_commit=$commit publication=false"
    $python = Get-Command python3,python -CommandType Application -ErrorAction SilentlyContinue | Where-Object { $_.Source -notmatch '[\\/]WindowsApps[\\/]' } | Select-Object -First 1
    $executable = if ($null -ne $python) { $python.Source } elseif ($IsWindows) { Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe' }
    if (-not $executable -or -not (Test-Path -LiteralPath $executable)) { throw 'Python 3 is required to verify retained real-package provenance.' }
    & $executable (Join-Path $repo 'scripts/Test-Linux51PackageProvenanceEvidence.py') --repository-root $repo
    if ($LASTEXITCODE -ne 0) { throw 'Real Linux package provenance evidence failed.' }
} finally {
    $resolved = [IO.Path]::GetFullPath($temporaryRoot)
    $expectedRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolved.StartsWith($expectedRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Provenance fixture cleanup escaped the temporary directory.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
