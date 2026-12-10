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
static Mat Image(float[] values) { var image = new Mat(2, 3, MatType.CV_32FC3); image.CopyFrom(values); return image; }
var bytes = Convert.FromBase64String(File.ReadAllText(args[0]));
var profile = args[1];
var hash = Sha(bytes);
Require(hash == "96522c777a9ff971e51d85bd8bf17a8494ce153fabe7c86712ff493527162d7c", "Fixture differs");
var provenance = new DnnModelProvenance(hash, "repository synthetic Identity fixture", "Apache-2.0", "float32-3x2x3-v1");
var options = new DnnSegmentationModelOptions(provenance, "input", "scores",
    new Image2BlobParams(new Scalar(1), new Size(3, 2)), 3, new Size(3, 2), new[] { "blue", "green", "red" }, 4);
using (var core = new Mat(1, 1, MatType.CV_8UC1)) Require(!core.Empty, "Core runtime did not load");
int inferences = 0, maskPixels = 0, rejectedBatches = 0, shapeRejections = 0;
string? missingDnnException = null;
if (profile == "mini")
{
    try { using var invalid = DnnSegmentationModel.FromOnnx(bytes, options); throw new InvalidOperationException("Mini unexpectedly supports DNN"); }
    catch (EntryPointNotFoundException error) { missingDnnException = error.GetType().FullName; }
    catch (OpenCvException error) when (error.Message.Contains("NOT_LINKED") || error.Message.Contains("not linked")) { missingDnnException = error.GetType().FullName; }
    using var core = new Mat(1, 3, MatType.CV_32FC1); core.CopyFrom(new[] { 1F, 2F, 3F });
    Require(core.ToArray<float>().SequenceEqual(new[] { 1F, 2F, 3F }), "Core did not recover after omitted DNN");
}
else
{
    float[] pixels = { 9, 1, 0, 0, 9, 1, 0, 1, 9, -2, -2, -3, 1, 4, 4, 7, 7, 7 };
    int[] expected = { 0, 1, 2, 0, 1, 0 }, reversed = { 0, 0, 1, 0, 1, 2 };
    DnnSegmentationResult[] saved;
    using (var model = DnnSegmentationModel.FromOnnx(bytes, options))
    using (var first = Image(pixels))
    using (var second = Image(pixels.AsEnumerable().Reverse().ToArray()))
    {
        Array.Clear(bytes, 0, bytes.Length);
        for (int i = 0; i < 32; i++)
        {
            var result = model.SegmentBatch(new[] { first, second });
            Require(result[0].ClassIndices.SequenceEqual(expected) && result[1].ClassIndices.SequenceEqual(reversed), "Batch pixel order/ties differ");
            Require(result.All(r => r.MaskSize == new Size(3, 2)), "Mask dimensions differ");
            inferences++; maskPixels += 12;
        }
        saved = model.SegmentBatch(new[] { first, second }); inferences++; maskPixels += 12;
        foreach (float badScore in new[] { float.NaN, float.PositiveInfinity, float.NegativeInfinity })
        {
            float[] badPixels = (float[])pixels.Clone(); badPixels[17] = badScore;
            using var bad = Image(badPixels);
            try { model.SegmentBatch(new[] { first, bad }); throw new InvalidOperationException("Non-finite output accepted"); }
            catch (DnnSegmentationOutputException error) { Require(error.Error == DnnSegmentationOutputError.NonFiniteScore && error.OutputName == "scores", "Wrong numeric failure"); rejectedBatches++; }
        }
        saved[0].ClassIndices[0] = 999; saved[0].Labels[0] = "changed"; options.Labels[0] = "changed";
        Require(model.Segment(first).ClassIndices.SequenceEqual(expected), "Model did not recover"); inferences++; maskPixels += 6;
        Require(first.ToArray<float>().SequenceEqual(pixels), "Borrowed input was modified");
        var wrong = new DnnSegmentationModelOptions(provenance, "input", "scores", options.Preprocessing, 3, new Size(2, 3), options.Labels, 4);
        using var wrongShape = DnnSegmentationModel.FromOnnx(ModelBytes(), wrong);
        try { wrongShape.Segment(first); throw new InvalidOperationException("Equal-count H/W permutation accepted"); }
        catch (DnnSegmentationOutputException error) { Require(error.Error == DnnSegmentationOutputError.Shape, "Wrong shape failure"); shapeRejections++; }
    }
    Require(saved[0].ClassIndices.SequenceEqual(expected) && saved[1].ClassIndices.SequenceEqual(reversed), "Masks did not survive owners");
    Require(saved[0].Labels.SequenceEqual(new[] { "blue", "green", "red" }), "Labels were not copied");
    using var mask = saved[0].CreateClassMask(); using var independent = saved[0].CreateClassMask();
    Require(mask.Type == MatType.CV_32SC1 && mask.Size == new Size(3, 2) && mask.ToArray<int>().SequenceEqual(expected), "Native class mask differs");
    mask.SetTo(new Scalar(123));
    Require(independent.ToArray<int>().SequenceEqual(expected) && saved[0].ClassIndices.SequenceEqual(expected), "Class masks alias");
}
byte[] ModelBytes() => Convert.FromBase64String(File.ReadAllText(args[0]));
var modules = Process.GetCurrentProcess().Modules.Cast<ProcessModule>()
    .Where(m => m.FileName != null && (Path.GetFileName(m.FileName).StartsWith("opencv", StringComparison.OrdinalIgnoreCase)
        || Path.GetFileName(m.FileName).StartsWith("libopencv_", StringComparison.Ordinal)
        || Path.GetFileName(m.FileName).Contains("JYPPX.OpenCV.Native")))
    .Select(m => new { path = m.FileName!, sha256 = Sha(File.ReadAllBytes(m.FileName!)) }).OrderBy(m => m.path, StringComparer.Ordinal).ToArray();
Require(modules.Length >= 3 && modules.All(m => m.path.StartsWith(Path.GetFullPath(AppContext.BaseDirectory), StringComparison.OrdinalIgnoreCase)), "Native load path escaped output");
Console.WriteLine(JsonSerializer.Serialize(new { status = "passed", profile, runtimeVersion = Environment.Version.ToString(),
    operatingSystem = RuntimeInformation.OSDescription, architecture = RuntimeInformation.ProcessArchitecture.ToString(),
    consumerAssemblyName = Assembly.GetExecutingAssembly().GetName().Name, consumerSha256 = Sha(File.ReadAllBytes(Assembly.GetExecutingAssembly().Location)),
    apiSha256 = Sha(File.ReadAllBytes(typeof(DnnSegmentationModel).Assembly.Location)), fixtureSha256 = hash,
    inferences, maskPixels, rejectedBatches, shapeRejections, missingDnnException, independentResults = true, modelOutputCoordinates = true,
    stableApiPromoted = false, nativeOpenCvVersion = OpenCvSharpBuildInfo.GetNativeOpenCvVersion(),
    nativeAbiVersion = OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion(), nativeRebuilt = false, native = modules }));
