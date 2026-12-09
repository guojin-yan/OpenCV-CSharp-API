[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [Parameter(Mandatory)][string]$WorkDirectory,
    [string]$ManagedPackage = 'artifacts/avif-icc51/packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',
    [string]$NativeArchive = 'artifacts/OpenCV-CSharp-API-5.1.0-win-x64-local.zip'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
if (-not $IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne [Runtime.InteropServices.Architecture]::X64) { throw 'This measurement requires Windows x64 and all seven matching .NET runtimes.' }
$python = Get-Command python3, python -CommandType Application -ErrorAction SilentlyContinue |
    Where-Object { $_.Source -notmatch '[\\/]WindowsApps[\\/]' } | Select-Object -First 1
$executable = if ($null -ne $python) { $python.Source } else { Join-Path $env:USERPROFILE '.cache/codex-runtimes/codex-primary-runtime/dependencies/python/python.exe' }
if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw 'Python 3 is required.' }
& $executable (Join-Path $repo 'scripts/TypedMatLifetime51Evidence.py') --repository-root $repo --measure $WorkDirectory --managed-package $ManagedPackage --native-archive $NativeArchive
if ($LASTEXITCODE -ne 0) { throw 'Typed Mat package lifetime measurement failed; original logs remain in WorkDirectory.' }
