param([string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$root = Join-Path $repo ('artifacts/android51-managed-compile/' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$sourcePath = Join-Path $repo 'samples/AndroidSmoke/MainActivity.cs'
$source = [IO.File]::ReadAllText($sourcePath).Replace("`r`n", "`n")
$sample = Join-Path $root 'MainActivity.cs'
$project = Join-Path $root 'AndroidManagedCompile.csproj'
$managedProject = [Security.SecurityElement]::Escape((Join-Path $repo 'src/OpenCvSharp/OpenCvSharp.csproj'))
$utf8 = [Text.UTF8Encoding]::new($false)
# Android framework stubs isolate managed API compilation. Hosted APK builds and
# actual Android execution remain separate, required checks.
$stubs = @'
namespace Android.OS { public sealed class Bundle { } }
namespace Android.App {
    [System.AttributeUsage(System.AttributeTargets.Class)]
    public sealed class ActivityAttribute : System.Attribute {
        public string? Name { get; set; }
        public string? Label { get; set; }
        public bool MainLauncher { get; set; }
        public bool Exported { get; set; }
    }
    public class Activity {
        protected virtual void OnCreate(Android.OS.Bundle? savedInstanceState) { }
        public void SetContentView(object view) { }
    }
}
namespace Android.Util { public static class Log { public static int Info(string tag, string value) => 0; } }
namespace Android.Widget {
    public sealed class TextView {
        public TextView(Android.App.Activity activity) { }
        public string? Text { get; set; }
        public float TextSize { get; set; }
    }
}
'@
$projectText = @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <OutputType>Library</OutputType>
    <EnableDefaultCompileItems>false</EnableDefaultCompileItems>
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>enable</Nullable>
  </PropertyGroup>
  <ItemGroup>
    <Compile Include="MainActivity.cs" />
    <Compile Include="AndroidFrameworkStubs.cs" />
    <ProjectReference Include="$managedProject" />
  </ItemGroup>
</Project>
"@
[IO.File]::WriteAllText((Join-Path $root 'AndroidFrameworkStubs.cs'), $stubs.Replace("`r`n", "`n"), $utf8)
[IO.File]::WriteAllText($project, $projectText.Replace("`r`n", "`n"), $utf8)
$cases = @(
    @{ Name = 'current-sample'; Source = $source; Error = '' },
    @{ Name = 'ambiguous-cv2'; Source = $source.Replace('CoreCv2.Sum(image)', 'Cv2.Sum(image)'); Error = 'CS0104' },
    @{ Name = 'method-instead-of-property'; Source = $source.Replace('decoded.Type !=', 'decoded.Type() !='); Error = 'CS1955' },
    @{ Name = 'foreign-mat-accessor'; Source = $source.Replace('decoded.GetValue<byte>', 'decoded.At<byte>'); Error = 'CS1061' }
)
$results = @()
foreach ($case in $cases) {
    if ($case.Name -cne 'current-sample' -and $case.Source -ceq $source) { throw "Compilation mutation did not change the sample: $($case.Name)" }
    [IO.File]::WriteAllText($sample, $case.Source, $utf8)
    $arguments = @('build', $project, '-c', 'Release', '--nologo', '-v:minimal')
    if ($case.Name -cne 'current-sample') { $arguments += @('--no-restore', '-t:Rebuild', '-p:BuildProjectReferences=false') }
    $output = @(& dotnet @arguments 2>&1)
    $code = $LASTEXITCODE
    $text = [string]::Join("`n", @($output | ForEach-Object { [string]$_ })) + "`n"
    $log = Join-Path $root ($case.Name + '.log')
    [IO.File]::WriteAllText($log, $text, $utf8)
    if ($case.Name -ceq 'current-sample') {
        if ($code -ne 0) { throw "Actual Android sample managed API compilation failed:`n$text" }
    } elseif ($code -eq 0 -or $text -notmatch ("\berror " + $case.Error + "\b")) {
        throw "Expected managed API compiler rejection $($case.Error) was missing:`n$text"
    }
    $results += [ordered]@{ Name = $case.Name; ExitCode = $code; ExpectedDiagnostic = $case.Error; LogSha256 = (Get-FileHash -LiteralPath $log -Algorithm SHA256).Hash.ToLowerInvariant() }
}
[IO.File]::WriteAllText($sample, $source, $utf8)
$record = [ordered]@{
    Source = 'samples/AndroidSmoke/MainActivity.cs'
    SourceSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($utf8.GetBytes($source))).ToLowerInvariant()
    Cases = $results
    AndroidSdkCompilation = $false
    NativeExecution = $false
}
[IO.File]::WriteAllText((Join-Path $root 'checks.json'), (($record | ConvertTo-Json -Depth 5) + "`n"), $utf8)
Write-Host "ANDROID_51_MANAGED_SAMPLE_COMPILE_OK actual_sample=true cases=4 android_sdk_compilation=false native_execution=false source_sha256=$($record.SourceSha256) logs=$root"
