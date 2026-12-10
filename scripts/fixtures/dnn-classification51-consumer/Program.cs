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
static Mat Image(params float[] values) { var image = new Mat(1, values.Length, MatType.CV_32FC1); image.CopyFrom(values); return image; }
var bytes = Convert.FromBase64String(File.ReadAllText(args[0]));
var profile = args[1];
var hash = Sha(bytes);
Require(hash == "f045925df15ac196dd352dfc88bdcfc660c1569c642bd2a751f8da464aaf4618", "Fixture differs");
var provenance = new DnnModelProvenance(hash, "repository synthetic Flatten fixture", "Apache-2.0", "float32-1x3-v1");
var options = new DnnClassificationModelOptions(provenance, "input", "scores",
    new Image2BlobParams(new Scalar(1), new Size(3, 1)), 1, new[] { "first", "second", "third" }, 4);
using (var recovery = new Mat(1, 1, MatType.CV_8UC1)) Require(!recovery.Empty, "Core runtime did not load");
int inferences = 0, scoreChecks = 0, rejectedBatches = 0;
string? missingDnnException = null;
if (profile == "mini")
{
    try { using var invalid = DnnClassificationModel.FromOnnx(bytes, options); throw new InvalidOperationException("Mini unexpectedly supports DNN"); }
    catch (EntryPointNotFoundException error) { missingDnnException = error.GetType().FullName; }
    catch (OpenCvException error) when (error.Message.Contains("NOT_LINKED") || error.Message.Contains("not linked")) { missingDnnException = error.GetType().FullName; }
    using var recovery = new Mat(1, 3, MatType.CV_32FC1); recovery.CopyFrom(new[] { 1F, 2F, 3F });
    Require(recovery.ToArray<float>().SequenceEqual(new[] { 1F, 2F, 3F }), "Core did not recover after omitted DNN");
}
else
{
    DnnClassificationResult[] saved;
    using (var model = DnnClassificationModel.FromOnnx(bytes, options))
    using (var first = Image(-1, 4, 2))
    using (var second = Image(7, 7, -3))
    {
        Array.Clear(bytes, 0, bytes.Length);
        for (int i = 0; i < 32; i++)
        {
            var result = model.ClassifyBatch(new[] { first, second });
            Require(result[0].ClassIndex == 1 && result[0].Label == "second" && result[0].Score == 4, "First prediction differs");
            Require(result[1].ClassIndex == 0 && result[1].Label == "first" && result[1].Score == 7, "Tie policy differs");
            Require(result[0].Scores.SequenceEqual(new[] { -1F, 4F, 2F }) && result[1].Scores.SequenceEqual(new[] { 7F, 7F, -3F }), "Batch score order differs");
            inferences++; scoreChecks += 6;
        }
        saved = model.ClassifyBatch(new[] { first, second }); inferences++; scoreChecks += 6;
        foreach (float badScore in new[] { float.NaN, float.PositiveInfinity, float.NegativeInfinity })
        {
            using var bad = Image(1, badScore, 3);
            try { model.ClassifyBatch(new[] { first, bad }); throw new InvalidOperationException("Non-finite output accepted"); }
            catch (DnnClassificationOutputException error) { Require(error.Error == DnnClassificationOutputError.NonFiniteScore && error.OutputName == "scores", "Wrong output failure"); rejectedBatches++; }
        }
        saved[0].Scores[0] = 999;
        options.Labels[0] = "changed";
        Require(model.Classify(second).Label == "first", "Labels not owned"); inferences++; scoreChecks += 3;
    }
    Require(saved[0].Scores.SequenceEqual(new[] { -1F, 4F, 2F }) && saved[1].Scores.SequenceEqual(new[] { 7F, 7F, -3F }), "Results did not survive owners");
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
    apiSha256 = Sha(File.ReadAllBytes(typeof(DnnClassificationModel).Assembly.Location)), fixtureSha256 = hash,
    inferences, scoreChecks, rejectedBatches, missingDnnException, independentResults = true, stableApiPromoted = false,
    nativeOpenCvVersion = OpenCvSharpBuildInfo.GetNativeOpenCvVersion(), nativeAbiVersion = OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion(),
    nativeRebuilt = false, native = modules }));
