using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.Json;
using JYPPX.OpenCvSharp;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.Dnn;

namespace DnnDiagnosticsProbe;

internal static class ProbeChecks
{
    private static void Check(bool value, string reason) { if (!value) throw new DiagnosticException("check-" + reason); }
    internal static object Run(string directory, string profile)
    {
        OnnxMetadata.Need(profile is "full" or "mini" or "managed", "check-profile");
        using var manifest = JsonDocument.Parse(Probe.ReadBounded(Path.Combine(directory, "manifest.json"), 65536));
        var fixtureRows = manifest.RootElement.GetProperty("fixtures").EnumerateArray().ToArray();
        int managedChecks = 0, rejectedPrefixes = 0, admissionRejections = 0;
        byte[] Bytes(string name) => Probe.Model(Path.Combine(directory, name + ".onnx.base64"), true);
        ProbeSpec Spec(string name) => Probe.Spec(Path.Combine(directory, name + ".probe.json"));
        ModelMetadata Inspect(string name) => OnnxMetadata.Inspect(Bytes(name));
        void Require(bool condition, string reason) { Check(condition, reason); managedChecks++; }
        void Reject(Action action, string reason)
        {
            try { action(); }
            catch (DiagnosticException error) { Require(error.Code == reason, "wrong-rejection-" + reason); return; }
            throw new DiagnosticException("check-accepted-" + reason);
        }
        foreach (var row in fixtureRows)
        {
            string name = row.GetProperty("name").GetString()!; var bytes = Bytes(name);
            Require(bytes.Length == row.GetProperty("modelBytes").GetInt32() && Probe.Sha(bytes) == row.GetProperty("modelSha256").GetString(), "model-manifest");
            Require(Probe.Sha(File.ReadAllBytes(Path.Combine(directory, name + ".probe.json"))) == row.GetProperty("specSha256").GetString(), "spec-manifest");
            Require(Spec(name).ModelSha256 == Probe.Sha(bytes), "spec-model-hash");
        }
        Require(Inspect("identity").Quantization.Length == 0, "identity-does-not-invent-parameters");
        var qdq = Inspect("qdq");
        Require(qdq.Quantization.Length == 2 && qdq.Quantization.All(q => q.Dtype == "uint8" && q.Signed == false && q.Scales!.SequenceEqual(new[] { 0.5F }) && q.ZeroPoints!.SequenceEqual(new long[] { 128 }) && q.ScaleSource == "model" && q.ZeroPointSource == "model" && q.Axis == null), "scalar-quantization");
        var perChannel = Inspect("per-channel");
        Require(perChannel.Quantization.All(q => q.Axis == 0 && q.AxisSource == "model" && q.AxisLengthValidated && q.Scales!.SequenceEqual(new[] { 0.5F, 2F }) && q.ZeroPoints!.SequenceEqual(new long[] { 128, 10 })), "per-channel-quantization");
        Require(Inspect("signed-zero").Quantization.All(q => q.Dtype == "int8" && q.Signed == true && q.ZeroPoints![0] == -5), "signed-zero-point");
        Require(Inspect("absent-zero").Quantization.All(q => q.ZeroPoints == null && q.ZeroPointSource == "absent" && q.UnknownReason == "zero-point-absent-no-default-invented"), "missing-zero-remains-unknown");
        Require(Inspect("implicit-axis").Quantization.All(q => q.Axis == 1 && q.AxisSource == "onnx-opset-axis-default" && q.AxisLengthValidated), "schema-axis-attribution");
        Require(Inspect("negative-axis").Quantization.All(q => q.Axis == -1 && q.AxisLengthValidated), "negative-axis");
        Require(Inspect("future-opset").Quantization.All(q => q.Scales == null && q.ZeroPoints == null && q.UnknownReason == "quantization-opset-not-inspected"), "future-schema-remains-unknown");
        Require(Inspect("external-scale").ExternalDataPresent && Inspect("external-scale").Quantization.All(q => q.Scales == null && q.UnknownReason == "external-initializer-not-read"), "external-data-not-read");
        Require(!Inspect("unknown-rank").Inputs[0].ShapeKnown, "unknown-rank-not-scalar");
        foreach (var item in new[] { ("bad-scale", "quantization-invalid-scale"), ("bad-scale-nan", "quantization-invalid-scale"),
            ("bad-scale-inf", "quantization-invalid-scale"), ("bad-scale-zero", "quantization-invalid-scale"),
            ("bad-length", "quantization-parameter-length-mismatch"), ("bad-axis", "quantization-axis-range"),
            ("bad-axis-length", "quantization-axis-length"), ("bad-scale-rank", "quantization-parameter-rank"), ("bad-zero-dtype", "quantization-zero-point-dtype"),
            ("bad-duplicate-input", "onnx-duplicate-io-name"), ("bad-ambiguous-scale", "onnx-ambiguous-tensor-data") })
        {
            Reject(() => Inspect(item.Item1), item.Item2);
            var rejected = Probe.Run(Bytes(item.Item1), Spec(item.Item1), DnnBackend.OpenCV, DnnTarget.Cpu);
            Require(!rejected.NativeAttempted && rejected.AdmissionFailure == item.Item2 && rejected.State == "Declared" && !rejected.FixedFixtureVerified, "pre-native-metadata-rejection"); admissionRejections++;
        }
        byte[] valid = Bytes("qdq");
        for (int length = 0; length < valid.Length; length++)
        {
            try { OnnxMetadata.Inspect(valid.Take(length).ToArray()); }
            catch (DiagnosticException) { rejectedPrefixes++; continue; }
            throw new DiagnosticException("check-accepted-truncated-model");
        }
        Require(rejectedPrefixes == valid.Length, "all-truncated-prefixes-rejected");
        foreach (var bytes in new[] { new byte[] { 0 }, new byte[] { 8, 128 }, new byte[] { 15 }, new byte[] { 8, 255, 255, 255, 255, 255, 255, 255, 255, 255, 2 } })
        {
            try { OnnxMetadata.Inspect(bytes); }
            catch (DiagnosticException) { managedChecks++; continue; }
            throw new DiagnosticException("check-malformed-protobuf-accepted");
        }
        Reject(() => Probe.EnumName<DnnBackend>("999"), "unknown-backend-or-target");
        Reject(() => Probe.EnumName<DnnTarget>("-1"), "unknown-backend-or-target");
        void Admission(Action<ProbeSpec> mutate, string reason)
        {
            var spec = Spec("identity"); mutate(spec); var result = Probe.Run(Bytes("identity"), spec, DnnBackend.OpenCV, DnnTarget.Cpu);
            Require(!result.NativeAttempted && result.AdmissionFailure == reason && !result.FixedFixtureVerified, "spec-admission-" + reason); admissionRejections++;
        }
        Admission(s => s.ModelSha256 = new string('0', 64), "model-sha256-mismatch");
        Admission(s => s.Source = "", "probe-spec-provenance");
        Admission(s => s.Shape = new[] { int.MaxValue, 8 }, "probe-input-shape");
        Admission(s => s.Values[0] = float.NaN, "probe-input-values");
        Admission(s => { s.Shape = new[] { 2, 4 }; }, "probe-model-input-contract");
        Admission(s => s.ExpectedOutputs[0].Name = "unrequested-output", "probe-incomplete-output-contract");
        foreach (var item in new[] { ("external-scale", "uninspected-external-or-nested-data"), ("tensor-attribute", "uninspected-external-or-nested-data"), ("unknown-rank", "probe-model-input-contract") })
        {
            var result = Probe.Run(Bytes(item.Item1), Spec(item.Item1), DnnBackend.OpenCV, DnnTarget.Cpu);
            Require(!result.NativeAttempted && result.AdmissionFailure == item.Item2, "uninspected-storage-not-executed"); admissionRejections++;
        }
        var owned = OnnxMetadata.Inspect(valid); Array.Clear(valid); Require(owned.Quantization[0].Scales![0] == 0.5F, "metadata-independent-of-model-bytes");
        owned.Quantization[0].Scales![0] = 99; Require(Inspect("qdq").Quantization[0].Scales![0] == 0.5F, "independent-inspections");
        var reports = new List<ProbeReport>(); int successfulInferences = 0, coreRecoveries = 0;
        void Recover()
        {
            using var matrix = new Mat(1, 3, MatType.CV_32FC1); matrix.CopyFrom<float>(new[] { 1F, 2F, 3F });
            Check(matrix.ToArray<float>().SequenceEqual(new[] { 1F, 2F, 3F }), "core-recovery"); coreRecoveries++;
        }
        if (profile == "full")
        {
            foreach (string name in new[] { "identity", "qdq", "per-channel" })
            {
                var report = Probe.Run(Bytes(name), Spec(name), DnnBackend.OpenCV, DnnTarget.Cpu); reports.Add(report);
                Check(report.FixedFixtureVerified && report.State == "Verified" && report.Outcome == "fixed-model-fixture-verified" && report.BackendState == "Available" && !report.BackendVerified && report.EffectiveBackend == null && report.EffectiveTarget == null, "native-" + name + "-" + report.ModelFailure?.Reason);
                successfulInferences++;
            }
            var unavailable = Probe.Run(Bytes("identity"), Spec("identity"), DnnBackend.OpenCV, DnnTarget.Cuda); reports.Add(unavailable);
            Check(unavailable.Outcome == "target-unavailable" && !unavailable.FixedFixtureVerified && !unavailable.BackendVerified && unavailable.BackendState == "Declared" && unavailable.EffectiveBackend == null && unavailable.AvailabilityFailure == "requested-target-not-advertised", "target-failure-no-fallback-claim"); Recover();
            var unsupported = Probe.Run(Bytes("unsupported"), Spec("unsupported"), DnnBackend.OpenCV, DnnTarget.Cpu); reports.Add(unsupported);
            Check(unsupported.RequestedPairAvailable && unsupported.State == "ModelFailure" && unsupported.ModelFailure != null && !unsupported.FixedFixtureVerified, "available-backend-model-failure"); Recover();
            var mismatch = Spec("identity"); mismatch.ExpectedOutputs[0].Sha256 = new string('0', 64);
            var wrongOutput = Probe.Run(Bytes("identity"), mismatch, DnnBackend.OpenCV, DnnTarget.Cpu); reports.Add(wrongOutput);
            Check(wrongOutput.ModelFailure?.Reason == "output-contract-mismatch" && wrongOutput.ModelFailure.Stage == "forward" && !wrongOutput.FixedFixtureVerified, "wrong-output-not-verified"); Recover();
            var noContract = Spec("identity"); noContract.ExpectedOutputs = Array.Empty<ExpectedOutput>();
            var unverified = Probe.Run(Bytes("identity"), noContract, DnnBackend.OpenCV, DnnTarget.Cpu); reports.Add(unverified);
            Check(unverified.State == "Available" && !unverified.FixedFixtureVerified, "execution-without-contract-not-verified");
            for (int i = 0; i < 16; i++)
            {
                var recovery = Probe.Run(Bytes("qdq"), Spec("qdq"), DnnBackend.OpenCV, DnnTarget.Cpu);
                Check(recovery.FixedFixtureVerified, "repeated-owned-probe"); successfulInferences++;
            }
            string saved = JsonSerializer.Serialize(reports[1], Probe.Json); GC.Collect(); GC.WaitForPendingFinalizers();
            Check(saved == JsonSerializer.Serialize(reports[1], Probe.Json), "copied-report-survives-native-owners");
        }
        else if (profile == "mini")
        {
            foreach (string name in new[] { "identity", "qdq" })
            {
                var report = Probe.Run(Bytes(name), Spec(name), DnnBackend.OpenCV, DnnTarget.Cpu); reports.Add(report);
                Check(report.Outcome == "runtime-unavailable" && report.State == "Declared" && report.AvailabilityFailure != null && !report.FixedFixtureVerified && report.ModelFailure == null, "mini-module-not-model-failure"); Recover();
            }
        }
        var modules = profile == "managed" ? Array.Empty<object>() : Process.GetCurrentProcess().Modules.Cast<ProcessModule>()
            .Where(m => Path.GetFileName(m.FileName).StartsWith("opencv", StringComparison.OrdinalIgnoreCase) || Path.GetFileName(m.FileName).StartsWith("libopencv_", StringComparison.Ordinal) || Path.GetFileName(m.FileName).Contains("JYPPX.OpenCV.Native", StringComparison.Ordinal))
            .OrderBy(m => m.FileName, StringComparer.Ordinal).Select(m => (object)new { path = m.FileName, sha256 = Probe.Sha(File.ReadAllBytes(m.FileName)), bytes = new FileInfo(m.FileName).Length }).ToArray();
        return new { status = "passed", profile, managedChecks, rejectedPrefixes, admissionRejections, successfulInferences, coreRecoveries,
            runtimeVersion = Environment.Version.ToString(), architecture = RuntimeInformation.ProcessArchitecture.ToString(), operatingSystem = RuntimeInformation.OSDescription,
            assemblySha256 = Probe.Sha(File.ReadAllBytes(Assembly.GetExecutingAssembly().Location)), apiSha256 = Probe.Sha(File.ReadAllBytes(typeof(Net).Assembly.Location)),
            nativeOpenCvVersion = profile == "managed" ? null : OpenCvSharpBuildInfo.GetNativeOpenCvVersion(), nativeAbiVersion = profile == "managed" ? (int?)null : OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion(),
            stableApiPromoted = false, nativeRebuilt = false, modelAccuracyProven = false, native = modules, reports };
    }
}
