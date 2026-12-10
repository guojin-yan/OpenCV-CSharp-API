using System.Text.Json;
using JYPPX.OpenCvSharp.Dnn;

namespace DnnDiagnosticsProbe;

internal static class Program
{
    private static int Main(string[] args)
    {
        try
        {
            bool base64 = args.LastOrDefault() == "--base64";
            if (base64) args = args.Take(args.Length - 1).ToArray();
            if (args.Length == 3 && args[0] == "inspect")
            {
                var model = Probe.Model(args[1], base64); string hash = Probe.Sha(model);
                OnnxMetadata.Need(Probe.IsSha(args[2]) && hash == args[2], "model-sha256-mismatch");
                Emit(new { schemaVersion = 1, status = "declared-model-metadata", modelSha256 = hash, nativeAttempted = false, metadata = OnnxMetadata.Inspect(model) }); return 0;
            }
            if (args.Length == 5 && args[0] == "probe")
            {
                var backend = Probe.EnumName<DnnBackend>(args[3]); var target = Probe.EnumName<DnnTarget>(args[4]);
                var report = Probe.Run(Probe.Model(args[1], base64), Probe.Spec(args[2]), backend, target); Emit(report);
                return report.FixedFixtureVerified ? 0 : 2;
            }
            if (args.Length == 3 && args[0] == "check") { Emit(ProbeChecks.Run(args[1], args[2])); return 0; }
            Emit(new { status = "usage", commands = new[] { "inspect MODEL SHA256 [--base64]", "probe MODEL SPEC_JSON BACKEND TARGET [--base64]", "check FIXTURES_DIRECTORY full|mini|managed" } }); return 2;
        }
        catch (DiagnosticException error) { Emit(new { status = "rejected", reason = error.Code }); return 2; }
        catch (JsonException) { Emit(new { status = "rejected", reason = "invalid-json" }); return 2; }
        catch (IOException) { Emit(new { status = "rejected", reason = "file-read-failed" }); return 2; }
        catch (UnauthorizedAccessException) { Emit(new { status = "rejected", reason = "file-access-denied" }); return 2; }
    }
    private static void Emit(object value) => Console.WriteLine(JsonSerializer.Serialize(value, Probe.Json));
}
