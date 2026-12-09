using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.ImgCodecs;
using Codec = JYPPX.OpenCvSharp.ImgCodecs.Cv2;

static void Require(bool ok, string message) { if (!ok) throw new InvalidOperationException(message); }
static string Sha(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
static ImageDecodeOptions Limits(int bytes, long icc) => new(bytes, 100, 100, 10000, 1, true, true,
    long.MaxValue, icc, false, true);

string fixtures = Path.GetFullPath(args[0]);
byte[] with = File.ReadAllBytes(Path.Combine(fixtures, "with-icc.jp2"));
byte[] without = File.ReadAllBytes(Path.Combine(fixtures, "without-icc.jp2"));
byte[] expectedRgb = File.ReadAllBytes(Path.Combine(fixtures, "pixels.rgb"));
Require(Sha(with) == "01e57e2194559bdd923a4de6bf9cf93a28deadb04fb5c58f5c836903b917dc99", "Wrong ICC fixture");
Require(Sha(expectedRgb) == "ed4854d2929b3c27b2e988aa6ed26f75d80bcf449cb987331c8a1b2e270ebfc4", "Wrong RGB fixture");
Require(Codec.Identify(with).IccProfileBytes == 588 && Codec.Identify(with).IsIccProfileSizeKnown, "Stored ICC length differs");
Require(Codec.Identify(without).IsIccProfileSizeKnown && Codec.Identify(without).IccProfileBytes == 0, "ICC absence differs");
int rejects = 0;
try { using Mat rejected = Codec.ImDecode(with, Limits(with.Length, 587)); }
catch (InvalidDataException error) when (error.Message.Contains("ICC")) { rejects++; }
try { using Mat rejected = Codec.ImDecode(new ReadOnlySpan<byte>(with), Limits(with.Length, 587)); }
catch (InvalidDataException error) when (error.Message.Contains("ICC")) { rejects++; }
using (var stream = new MemoryStream(with))
{
    try { using Mat rejected = Codec.ImDecode(stream, Limits(with.Length, 587)); }
    catch (InvalidDataException error) when (error.Message.Contains("ICC")) { rejects++; }
    Require(stream.Position == 0, "Seek position changed after rejection");
}
Require(rejects == 3, "Oversized ICC reached native decode");
byte[] expectedBgr = (byte[])expectedRgb.Clone();
for (int i = 0; i < expectedBgr.Length; i += 3) (expectedBgr[i], expectedBgr[i + 2]) = (expectedBgr[i + 2], expectedBgr[i]);
var outputs = new List<object>();
foreach (byte[] encoded in new[] { with, without })
{
    using Mat decoded = Codec.ImDecode(encoded, Limits(encoded.Length, 588), ImreadModes.Unchanged);
    Require(decoded.Rows == 3 && decoded.Cols == 4 && decoded.Type == MatType.CV_8UC3, "Wrong actual JP2 decode geometry/type");
    byte[] pixels = new byte[decoded.ByteLength]; decoded.CopyTo(pixels);
    Require(pixels.SequenceEqual(expectedBgr), "Actual JP2 pixels differ from independently decoded RGB");
    outputs.Add(new { encodedSha256 = Sha(encoded), pixelSha256 = Sha(pixels), rows = decoded.Rows, columns = decoded.Cols });
}
var native = Process.GetCurrentProcess().Modules.Cast<ProcessModule>()
    .Where(m => m.ModuleName!.Equals("JYPPX.OpenCV.Native.dll", StringComparison.OrdinalIgnoreCase) || m.ModuleName.StartsWith("opencv_", StringComparison.OrdinalIgnoreCase))
    .Select(m => new { path = Path.GetFullPath(m.FileName), sha256 = Sha(File.ReadAllBytes(m.FileName)) }).OrderBy(m => m.path, StringComparer.Ordinal).ToArray();
Require(native.Length >= 3 && native.All(m => m.path.StartsWith(Path.GetFullPath(AppContext.BaseDirectory), StringComparison.OrdinalIgnoreCase)), "Native payload did not load from consumer output");
Console.WriteLine(JsonSerializer.Serialize(new { status = "passed", framework = System.Runtime.InteropServices.RuntimeInformation.FrameworkDescription,
    iccBytes = 588, preNativeRejections = rejects, decoded = outputs, native, apiSha256 = Sha(File.ReadAllBytes(typeof(Mat).Assembly.Location)) }));
