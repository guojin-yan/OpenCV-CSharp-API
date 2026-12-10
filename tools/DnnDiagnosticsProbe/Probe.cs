using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using JYPPX.OpenCvSharp;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.Dnn;

namespace DnnDiagnosticsProbe;

internal sealed class ExpectedOutput
{
    public string Name { get; set; } = "";
    public string Dtype { get; set; } = "";
    public int[] Shape { get; set; } = Array.Empty<int>();
    public string Sha256 { get; set; } = "";
}
internal sealed class ProbeSpec
{
    public int SchemaVersion { get; set; }
    public string ModelSha256 { get; set; } = "";
    public string Source { get; set; } = "";
    public string License { get; set; } = "";
    public string PreprocessingRevision { get; set; } = "";
    public string InputName { get; set; } = "";
    public int[] Shape { get; set; } = Array.Empty<int>();
    public float[] Values { get; set; } = Array.Empty<float>();
    public ExpectedOutput[] ExpectedOutputs { get; set; } = Array.Empty<ExpectedOutput>();
    internal void Validate()
    {
        OnnxMetadata.Need(SchemaVersion == 1 && Probe.IsSha(ModelSha256), "probe-spec-identity");
        foreach (var text in new[] { Source, License, PreprocessingRevision, InputName })
            OnnxMetadata.Need(!string.IsNullOrWhiteSpace(text) && text.Length <= 512 && !text.Any(char.IsControl), "probe-spec-provenance");
        OnnxMetadata.Need(Shape != null && Shape.Length == 2 && Shape.All(v => v > 0) && (long)Shape[0] * Shape[1] <= 1048576, "probe-input-shape");
        OnnxMetadata.Need(Values != null && Values.Length == (long)Shape![0] * Shape[1] && Values.All(float.IsFinite), "probe-input-values");
        OnnxMetadata.Need(ExpectedOutputs != null && ExpectedOutputs.Length <= 64, "probe-output-contract");
        var names = new HashSet<string>(StringComparer.Ordinal);
        foreach (var output in ExpectedOutputs!)
            OnnxMetadata.Need(output != null && !string.IsNullOrEmpty(output.Name) && output.Name.Length <= 4096 && !output.Name.Contains('\0') &&
                names.Add(output.Name) && (output.Dtype == "float32" || output.Dtype == "uint8" || output.Dtype == "int8") &&
                output.Shape != null && output.Shape.Length == 2 && output.Shape.All(v => v > 0) && (long)output.Shape[0] * output.Shape[1] <= 1048576 && Probe.IsSha(output.Sha256), "probe-output-contract");
    }
}
internal sealed class OutputObservation
{
    public string Name { get; set; } = "";
    public string Dtype { get; set; } = "";
    public int Rank { get; set; }
    public int[]? Shape { get; set; }
    public ulong Elements { get; set; }
    public string Sha256 { get; set; } = "";
}
internal sealed class ModelFailure
{
    public string? LayerName { get; set; }
    public int? LayerId { get; set; }
    public string? OperationType { get; set; }
    public string Stage { get; set; } = "";
    public string Reason { get; set; } = "";
}
internal sealed class ProbeReport
{
    public int SchemaVersion { get; set; } = 1;
    public string Status { get; set; } = "internal-diagnostic-prototype";
    public string ModelSha256 { get; set; } = "";
    public string RequestedBackend { get; set; } = "";
    public string RequestedTarget { get; set; } = "";
    public string[] AvailableTargets { get; set; } = Array.Empty<string>();
    public bool RequestedPairAvailable { get; set; }
    public bool NativeAttempted { get; set; }
    public string State { get; set; } = "Declared";
    public string Outcome { get; set; } = "not-executed";
    public string? AdmissionFailure { get; set; }
    public string? AvailabilityFailure { get; set; }
    public ModelFailure? ModelFailure { get; set; }
    public string? EffectiveBackend { get; set; }
    public string? EffectiveTarget { get; set; }
    public string FallbackStatus { get; set; } = "not-executed";
    public bool FixedFixtureVerified { get; set; }
    public string VerificationScope { get; set; } = "fixed-model-outputs-only";
    public string BackendState { get; set; } = "Declared";
    public bool BackendVerified { get; set; }
    public bool ArbitraryModelAccuracyProven { get; set; }
    public ModelMetadata? Metadata { get; set; }
    public OutputObservation[] Outputs { get; set; } = Array.Empty<OutputObservation>();
}

internal static class Probe
{
    internal static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = true, MaxDepth = 24, UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow };
    internal static string Sha(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
    internal static bool IsSha(string? value) => value != null && value.Length == 64 && value.All(c => (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'));
    internal static byte[] ReadBounded(string path, int limit)
    {
        using var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        OnnxMetadata.Need(input.Length <= limit, "file-byte-limit");
        using var output = new MemoryStream(); var buffer = new byte[8192]; int count;
        while ((count = input.Read(buffer, 0, buffer.Length)) != 0)
        {
            OnnxMetadata.Need(output.Length + count <= limit, "file-byte-limit"); output.Write(buffer, 0, count);
        }
        return output.ToArray();
    }
    internal static byte[] Model(string path, bool base64)
    {
        var bytes = ReadBounded(path, base64 ? OnnxMetadata.MaxModelBytes * 2 : OnnxMetadata.MaxModelBytes);
        if (!base64) return bytes;
        try { bytes = Convert.FromBase64String(System.Text.Encoding.ASCII.GetString(bytes)); }
        catch (FormatException) { throw new DiagnosticException("model-invalid-base64"); }
        OnnxMetadata.Need(bytes.Length <= OnnxMetadata.MaxModelBytes, "model-byte-limit"); return bytes;
    }
    internal static ProbeSpec Spec(string path)
    {
        var spec = JsonSerializer.Deserialize<ProbeSpec>(ReadBounded(path, 16 * 1024 * 1024), Json);
        OnnxMetadata.Need(spec != null, "probe-spec-missing"); spec!.Validate(); return spec;
    }
    internal static T EnumName<T>(string value) where T : struct, Enum
    {
        string? name = Enum.GetNames<T>().FirstOrDefault(n => n.Equals(value, StringComparison.OrdinalIgnoreCase));
        OnnxMetadata.Need(name != null, "unknown-backend-or-target"); return Enum.Parse<T>(name!);
    }
    internal static ProbeReport Run(byte[] model, ProbeSpec spec, DnnBackend backend, DnnTarget target)
    {
        var report = new ProbeReport { ModelSha256 = Sha(model), RequestedBackend = backend.ToString(), RequestedTarget = target.ToString() };
        try
        {
            spec.Validate(); OnnxMetadata.Need(report.ModelSha256 == spec.ModelSha256, "model-sha256-mismatch");
            var metadata = OnnxMetadata.Inspect(model); report.Metadata = metadata;
            OnnxMetadata.Need(!metadata.ExternalDataPresent && !metadata.NestedGraphsPresent && !metadata.UninspectedTensorStoragePresent, "uninspected-external-or-nested-data");
            var input = metadata.Inputs.SingleOrDefault(i => i.Name == spec.InputName);
            OnnxMetadata.Need(input != null && metadata.Inputs.Length == 1 && input.Dtype == 1 && input.ShapeKnown && input.Shape.Length == 2 &&
                input.Shape.Select((n, i) => n == null || n == spec.Shape[i]).All(v => v), "probe-model-input-contract");
            if (spec.ExpectedOutputs.Length > 0)
                OnnxMetadata.Need(spec.ExpectedOutputs.Select(o => o.Name).OrderBy(n => n, StringComparer.Ordinal).SequenceEqual(metadata.Outputs.Select(o => o.Name).OrderBy(n => n, StringComparer.Ordinal)), "probe-incomplete-output-contract");
        }
        catch (DiagnosticException error) { report.AdmissionFailure = error.Code; report.Outcome = "admission-rejected"; return report; }
        report.NativeAttempted = true;
        try
        {
            var targets = JYPPX.OpenCvSharp.Dnn.Cv2.GetAvailableTargets(backend);
            report.AvailableTargets = targets.Select(t => t.ToString()).OrderBy(t => t, StringComparer.Ordinal).ToArray();
            report.RequestedPairAvailable = targets.Contains(target);
        }
        catch (EntryPointNotFoundException) { report.AvailabilityFailure = "dnn-entrypoint-unavailable"; }
        catch (DllNotFoundException) { report.AvailabilityFailure = "native-library-unavailable"; }
        catch (BadImageFormatException) { report.AvailabilityFailure = "native-library-architecture"; }
        catch (OpenCvException) { report.AvailabilityFailure = "native-backend-query-rejected"; }
        if (report.AvailabilityFailure != null) { report.Outcome = "runtime-unavailable"; return report; }
        if (!report.RequestedPairAvailable) { report.AvailabilityFailure = "requested-target-not-advertised"; report.Outcome = "target-unavailable"; return report; }
        report.State = "Available"; report.BackendState = "Available"; string stage = "load";
        try
        {
            using var net = Net.ReadNetFromOnnx(model);
            stage = "finalize"; net.SetPreferableBackend(backend); net.SetPreferableTarget(target);
            using var input = new Mat(spec.Shape[0], spec.Shape[1], MatType.CV_32FC1); input.CopyFrom<float>(spec.Values);
            net.SetInput(input, spec.InputName); net.FinalizeNetwork(); stage = "forward";
            string[] names = report.Metadata!.Outputs.Select(o => o.Name).ToArray(); var matrices = net.Forward(names);
            try
            {
                OnnxMetadata.Need(matrices.Length == names.Length, "output-count-mismatch");
                var observations = new List<OutputObservation>();
                for (int i = 0; i < names.Length; i++) observations.Add(Observe(names[i], matrices[i]));
                report.Outputs = observations.ToArray();
            }
            finally { foreach (var matrix in matrices) matrix?.Dispose(); }
            OnnxMetadata.Need(input.ToArray<float>().SequenceEqual(spec.Values), "borrowed-input-changed");
            foreach (var expected in spec.ExpectedOutputs)
            {
                var actual = report.Outputs.Single(o => o.Name == expected.Name);
                OnnxMetadata.Need(actual.Dtype == expected.Dtype && actual.Shape != null && actual.Shape.SequenceEqual(expected.Shape) && actual.Sha256 == expected.Sha256, "output-contract-mismatch");
            }
            // OpenCV exposes no effective accelerator query in this ABI. Never verify a requested accelerator through a potentially silent CPU fallback.
            bool cpu = backend == DnnBackend.OpenCV && target == DnnTarget.Cpu;
            report.FixedFixtureVerified = cpu && spec.ExpectedOutputs.Length > 0;
            report.State = report.FixedFixtureVerified ? "Verified" : "Available";
            report.Outcome = report.FixedFixtureVerified ? "fixed-model-fixture-verified" : "executed-effective-target-unproven";
            report.FallbackStatus = "unobserved-no-native-effective-target-query";
        }
        catch (OpenCvException) { Fail(report, stage, "native-model-" + stage + "-rejected"); }
        catch (DiagnosticException error) { Fail(report, stage, error.Code); }
        return report;
    }
    private static void Fail(ProbeReport report, string stage, string reason)
    {
        report.State = "ModelFailure"; report.Outcome = "model-rejected"; report.FixedFixtureVerified = false;
        report.ModelFailure = new ModelFailure { Stage = stage, Reason = reason }; report.FallbackStatus = "unobserved";
    }
    private static OutputObservation Observe(string name, Mat matrix)
    {
        ulong total = matrix.Total.ToUInt64();
        OnnxMetadata.Need(total > 0 && total <= 1048576 && matrix.Channels == 1, "output-element-limit");
        byte[] bytes; string dtype;
        if (matrix.Depth == MatType.CV_32F)
        {
            dtype = "float32"; var values = matrix.ToArray<float>(); OnnxMetadata.Need(values.All(float.IsFinite), "output-nonfinite");
            bytes = new byte[checked(values.Length * 4)];
            for (int i = 0; i < values.Length; i++) BinaryPrimitives.WriteInt32LittleEndian(bytes.AsSpan(i * 4, 4), BitConverter.SingleToInt32Bits(values[i]));
        }
        else if (matrix.Depth == MatType.CV_8U) { dtype = "uint8"; bytes = matrix.ToArray<byte>(); }
        else if (matrix.Depth == MatType.CV_8S) { dtype = "int8"; bytes = matrix.ToArray<sbyte>().Select(v => unchecked((byte)v)).ToArray(); }
        else throw new DiagnosticException("output-dtype-not-inspected");
        return new OutputObservation { Name = name, Dtype = dtype, Rank = matrix.Dims, Shape = matrix.Dims == 2 ? new[] { matrix.Rows, matrix.Cols } : null, Elements = total, Sha256 = Sha(bytes) };
    }
}
