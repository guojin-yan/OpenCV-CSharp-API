using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using JYPPX.OpenCvSharp;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.Dnn;

static void Require(bool value, string reason) { if (!value) throw new InvalidOperationException(reason); }
static string Sha(byte[] bytes) { using var hash = SHA256.Create(); return BitConverter.ToString(hash.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant(); }
static Mat Image(float[] values) { var image = new Mat(4, 6, MatType.CV_32FC1); image.CopyFrom(values); return image; }
var bytes = Convert.FromBase64String(File.ReadAllText(args[0])); var profile = args[1]; var hash = Sha(bytes);
Require(hash == "87975597041939f9fea5dccc9728c42e40c82d851cefb04607d32eae73d3f235", "Fixture differs");
var provenance = new DnnModelProvenance(hash, "repository synthetic Identity fixture", "Apache-2.0", "normalized-xyxy-confidence-class-v1");
DnnDetectionModelOptions Options(DnnDetectionNmsPolicy policy = DnnDetectionNmsPolicy.ClassAware, float score = 0.5F, Size? size = null)
    => new DnnDetectionModelOptions(provenance, "input", "detections", new Image2BlobParams(new Scalar(1), size ?? new Size(6, 4)),
        1, 4, new[] { "first", "second" }, score, 0.5F, policy, 4);
using (var core = new Mat(1, 1, MatType.CV_8UC1)) Require(!core.Empty, "Core runtime did not load");
int inferences = 0, detectionChecks = 0, rejectedBatches = 0, shapeRejections = 0, nmsPolicies = 0;
string? missingDnnException = null;
if (profile == "mini")
{
    try { using var invalid = DnnDetectionModel.FromOnnx(bytes, Options()); throw new InvalidOperationException("Mini unexpectedly supports DNN"); }
    catch (EntryPointNotFoundException error) { missingDnnException = error.GetType().FullName; }
    catch (OpenCvException error) when (error.Message.Contains("NOT_LINKED") || error.Message.Contains("not linked")) { missingDnnException = error.GetType().FullName; }
    using var core = new Mat(1, 3, MatType.CV_32FC1); core.CopyFrom(new[] { 1F, 2F, 3F });
    Require(core.ToArray<float>().SequenceEqual(new[] { 1F, 2F, 3F }), "Core did not recover after omitted DNN");
}
else
{
    float[] pixels = { 0, 0, 1, 1, 0.9F, 0, 0, 0, 1, 1, 0.8F, 0, 0, 0, 1, 1, 0.8F, 1, 0, 0, 0.5F, 1, 0.5F, 1 };
    void Check(DnnDetectionResult result, int[] expected, Size size)
    {
        Require(result.ImageSize == size && result.Detections.Select(d => d.SourceIndex).SequenceEqual(expected), "Detection order differs");
        foreach (var d in result.Detections)
        {
            Require(d.Box == new Rect2d(0, 0, d.SourceIndex == 3 ? size.Width * 0.5 : size.Width, size.Height), "Original-image box differs");
            Require(d.ClassId == (d.SourceIndex >= 2 ? 1 : 0) && d.Label == (d.ClassId == 0 ? "first" : "second"), "Class or label differs");
            Require(d.Score == pixels[d.SourceIndex * 6 + 4], "Score differs"); detectionChecks++;
        }
    }
    DnnDetectionResult[] saved;
    using (var model = DnnDetectionModel.FromOnnx(bytes, Options()))
    using (var first = Image(pixels))
    {
        Array.Clear(bytes, 0, bytes.Length);
        for (int i = 0; i < 16; i++) { Check(model.Detect(first), new[] { 0, 2 }, new Size(6, 4)); inferences++; }
        foreach (int count in new[] { 4, 1, 2, 1 })
        {
            var results = model.DetectBatch(Enumerable.Repeat(first, count).ToArray()); inferences++;
            Require(results.Length == count, "Batch count differs"); foreach (var result in results) Check(result, new[] { 0, 2 }, first.Size);
        }
        saved = model.DetectBatch(new[] { first, first }); inferences++;
        saved[0].Detections[0] = null!; Check(saved[0], new[] { 0, 2 }, first.Size);
        var invalids = new[] { (18, float.NaN, DnnDetectionOutputError.NonFiniteValue),
            (22, float.PositiveInfinity, DnnDetectionOutputError.NonFiniteValue), (23, float.NegativeInfinity, DnnDetectionOutputError.NonFiniteValue),
            (22, -0.1F, DnnDetectionOutputError.ScoreRange), (22, 1.1F, DnnDetectionOutputError.ScoreRange),
            (23, 0.5F, DnnDetectionOutputError.ClassId), (23, -1F, DnnDetectionOutputError.ClassId), (23, 2F, DnnDetectionOutputError.ClassId),
            (18, -0.1F, DnnDetectionOutputError.Box), (20, 1.1F, DnnDetectionOutputError.Box),
            (20, 0F, DnnDetectionOutputError.Box), (18, 0.75F, DnnDetectionOutputError.Box) };
        foreach (var item in invalids)
        {
            var values = (float[])pixels.Clone(); values[item.Item1] = item.Item2; using var bad = Image(values);
            try { model.DetectBatch(new[] { first, bad }); throw new InvalidOperationException("Malformed batch accepted"); }
            catch (DnnDetectionOutputException error) { Require(error.Error == item.Item3 && error.OutputName == "detections", "Wrong structured error"); rejectedBatches++; }
            Check(model.Detect(first), new[] { 0, 2 }, first.Size); inferences++;
        }
        Require(pixels.SequenceEqual(first.ToArray<float>()), "Borrowed input changed");
    }
    Check(saved[0], new[] { 0, 2 }, new Size(6, 4)); Check(saved[1], new[] { 0, 2 }, new Size(6, 4));
    foreach (var policy in new[] { DnnDetectionNmsPolicy.None, DnnDetectionNmsPolicy.ClassAware, DnnDetectionNmsPolicy.ClassAgnostic })
    {
        using var model = DnnDetectionModel.FromOnnx(Convert.FromBase64String(File.ReadAllText(args[0])), Options(policy)); using var image = Image(pixels);
        Check(model.Detect(image), policy == DnnDetectionNmsPolicy.None ? new[] { 0, 1, 2 } :
            policy == DnnDetectionNmsPolicy.ClassAware ? new[] { 0, 2 } : new[] { 0 }, image.Size); inferences++; nmsPolicies++;
    }
    using (var model = DnnDetectionModel.FromOnnx(Convert.FromBase64String(File.ReadAllText(args[0])), Options(size: new Size(4, 6))))
    using (var image = Image(pixels))
    {
        try { model.Detect(image); throw new InvalidOperationException("Equal-element shape mismatch accepted"); }
        catch (DnnDetectionOutputException error) { Require(error.Error == DnnDetectionOutputError.Shape, "Wrong shape error"); shapeRejections++; }
    }
    using (var model = DnnDetectionModel.FromOnnx(Convert.FromBase64String(File.ReadAllText(args[0])), Options()))
    using (var first = Image(pixels))
    using (var large = new Mat())
    {
        JYPPX.OpenCvSharp.ImgProc.Cv2.Resize(first, large, new Size(12, 8), interpolation: JYPPX.OpenCvSharp.ImgProc.InterpolationFlags.Nearest);
        var results = model.DetectBatch(new[] { first, large }); inferences++;
        Check(results[0], new[] { 0, 2 }, first.Size); Check(results[1], new[] { 0, 2 }, large.Size);
    }
    using (var model = DnnDetectionModel.FromOnnx(Convert.FromBase64String(File.ReadAllText(args[0])), Options(score: 1)))
    using (var image = Image(pixels)) { Require(model.Detect(image).Detections.Length == 0, "Exclusive score threshold differs"); inferences++; }
}
var modules = Process.GetCurrentProcess().Modules.Cast<ProcessModule>()
    .Where(m => m.FileName != null && (Path.GetFileName(m.FileName).StartsWith("opencv", StringComparison.OrdinalIgnoreCase)
        || Path.GetFileName(m.FileName).StartsWith("libopencv_", StringComparison.Ordinal)
        || Path.GetFileName(m.FileName).Contains("JYPPX.OpenCV.Native")))
    .Select(m => new { path = m.FileName!, sha256 = Sha(File.ReadAllBytes(m.FileName!)) }).OrderBy(m => m.path, StringComparer.Ordinal).ToArray();
Require(modules.Length >= 3 && modules.All(m => m.path.StartsWith(Path.GetFullPath(AppContext.BaseDirectory), StringComparison.OrdinalIgnoreCase)), "Native load path escaped output");
Console.WriteLine(JsonSerializer.Serialize(new { status = "passed", profile, runtimeVersion = Environment.Version.ToString(),
    operatingSystem = RuntimeInformation.OSDescription, architecture = RuntimeInformation.ProcessArchitecture.ToString(),
    consumerAssemblyName = Assembly.GetExecutingAssembly().GetName().Name, consumerSha256 = Sha(File.ReadAllBytes(Assembly.GetExecutingAssembly().Location)),
    apiSha256 = Sha(File.ReadAllBytes(typeof(DnnDetectionModel).Assembly.Location)), fixtureSha256 = hash,
    inferences, detectionChecks, rejectedBatches, shapeRejections, nmsPolicies, missingDnnException,
    independentResults = true, originalImageCoordinates = true, stableApiPromoted = false,
    nativeOpenCvVersion = OpenCvSharpBuildInfo.GetNativeOpenCvVersion(), nativeAbiVersion = OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion(),
    nativeRebuilt = false, native = modules }));
