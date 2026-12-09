using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text.Json;
using JYPPX.OpenCvSharp;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.Tests;
using JYPPX.OpenCvSharp.Tests.Core;

internal static class Program
{
    private static string Hash(string path)
    {
        using (var hash = SHA256.Create())
        using (var stream = File.OpenRead(path))
            return BitConverter.ToString(hash.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
    }

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    private static int Main(string[] args)
    {
        try
        {
            using var input = JsonDocument.Parse(File.ReadAllText(args[0]));
            JsonElement expected = input.RootElement;
            string framework = expected.GetProperty("framework").GetString()!;
            string runtime = expected.GetProperty("runtime").GetString()!;
            string target = expected.GetProperty("targetFramework").GetString()!;
            Require(Environment.GetEnvironmentVariable(TestEnvironment.NativeSmokeVariable) == "1" &&
                TestEnvironment.IsNativeSmokeEnabled(), "Native test bodies must execute; smoke flag is required.");
            Require(RuntimeInformation.IsOSPlatform(OSPlatform.Windows) && RuntimeInformation.ProcessArchitecture == Architecture.X64,
                "Windows x64 process required.");
            Require(Environment.Version.ToString() == runtime && (RuntimeInformation.FrameworkDescription == ".NET " + runtime ||
                RuntimeInformation.FrameworkDescription == ".NET Core " + runtime),
                "Actual CLR version differs from the requested runtime.");
            Require(typeof(Program).Assembly.GetCustomAttribute<TargetFrameworkAttribute>()!.FrameworkName == target &&
                typeof(Mat).Assembly.GetCustomAttribute<TargetFrameworkAttribute>()!.FrameworkName == target,
                "Consumer and package assembly must use the exact target framework.");
            string corelib = typeof(object).Assembly.Location;
            Require(Path.GetFullPath(corelib).Equals(Path.GetFullPath(expected.GetProperty("corelibPath").GetString()!), StringComparison.OrdinalIgnoreCase),
                "Unexpected shared runtime location.");
            string api = typeof(Mat).Assembly.Location;
            Require(Path.GetDirectoryName(api) == AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar) &&
                Hash(api) == expected.GetProperty("apiSha256").GetString(), "Loaded managed package assembly differs.");
            OpenCvSharpBuildInfo.VerifyNativeRuntimeCompatibility();
            Require(OpenCvSharpBuildInfo.GetNativeOpenCvVersion() == "5.1.0" && OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion() == 1,
                "OpenCV version or native ABI differs.");

            string[] cases = expected.GetProperty("cases").EnumerateArray().Select(x => x.GetString()!).ToArray();
            MethodInfo[] methods = typeof(MatViewTests).GetMethods(BindingFlags.Public | BindingFlags.Instance | BindingFlags.DeclaredOnly);
            Require(methods.Length == 9 && methods.Select(x => x.Name).OrderBy(x => x, StringComparer.Ordinal)
                .SequenceEqual(cases.OrderBy(x => x, StringComparer.Ordinal)), "Exact nine original lifetime cases required.");
            var outcomes = new List<object>();
            foreach (string name in cases)
            {
                MethodInfo method = methods.Single(x => x.Name == name);
                Require(method.ReturnType == typeof(void) && method.GetParameters().Length == 0 &&
                    method.CustomAttributes.Any(x => x.AttributeType.FullName == "Xunit.FactAttribute"), "Original Fact method required.");
                Console.WriteLine("CASE_START " + name);
                var timer = Stopwatch.StartNew();
                method.Invoke(new MatViewTests(), null);
                timer.Stop();
                outcomes.Add(new { name, outcome = "passed", elapsedTicks = timer.ElapsedTicks });
                Console.WriteLine("CASE_PASS " + name);
            }
            var native = new List<object>();
            ProcessModule[] modules = Process.GetCurrentProcess().Modules.Cast<ProcessModule>().ToArray();
            string[] expectedNames = expected.GetProperty("nativePayload").EnumerateArray().Select(x => x.GetProperty("name").GetString()!).ToArray();
            string[] loadedNames = modules.Where(x => x.ModuleName!.StartsWith("opencv_", StringComparison.OrdinalIgnoreCase) ||
                x.ModuleName!.Equals("JYPPX.OpenCV.Native.dll", StringComparison.OrdinalIgnoreCase)).Select(x => x.ModuleName!).ToArray();
            Require(loadedNames.OrderBy(x => x, StringComparer.Ordinal).SequenceEqual(expectedNames.OrderBy(x => x, StringComparer.Ordinal)),
                "Exact source-build native module closure must be loaded.");
            foreach (JsonElement file in expected.GetProperty("nativePayload").EnumerateArray())
            {
                string name = file.GetProperty("name").GetString()!;
                ProcessModule module = modules.Single(x => x.ModuleName!.Equals(name, StringComparison.OrdinalIgnoreCase));
                string path = module.FileName!;
                Require(Path.GetDirectoryName(path) == AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar) &&
                    Hash(path) == file.GetProperty("sha256").GetString() && new FileInfo(path).Length == file.GetProperty("bytes").GetInt64(),
                    "Loaded native DLL must match the source-build archive in the consumer directory: " + name);
                native.Add(new { name, path, bytes = new FileInfo(path).Length, sha256 = Hash(path) });
            }
            File.WriteAllText(args[1], JsonSerializer.Serialize(new {
                framework, status = "passed", total = 9, executed = 9, passed = 9, failed = 0, skipped = 0,
                nativeSmokeEnabled = TestEnvironment.IsNativeSmokeEnabled(), targetFramework = target,
                runtime = Environment.Version.ToString(), frameworkDescription = RuntimeInformation.FrameworkDescription,
                architecture = RuntimeInformation.ProcessArchitecture.ToString(), corelibPath = corelib, corelibSha256 = Hash(corelib),
                apiPath = api, apiSha256 = Hash(api), openCvVersion = OpenCvSharpBuildInfo.GetNativeOpenCvVersion(),
                nativeAbiVersion = OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion(), nativePayload = native, cases = outcomes,
                testRunner = "direct-invocation-of-unchanged-xunit-facts", stopwatchFrequency = Stopwatch.Frequency
            }, new JsonSerializerOptions { WriteIndented = true }) + "\n");
            Console.WriteLine("TYPED_MAT_PACKAGE_LIFETIME_OK framework=" + framework + " runtime=" + runtime + " passed=9 skipped=0 native=43");
            return 0;
        }
        catch (Exception exception)
        {
            Console.Error.WriteLine(exception);
            return 1;
        }
    }
}
