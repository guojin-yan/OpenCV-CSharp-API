using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.ImgCodecs;
using Codec = JYPPX.OpenCvSharp.ImgCodecs.Cv2;

static void Require(bool ok, string message) { if (!ok) throw new InvalidOperationException(message); }
static string Sha(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
static ImageDecodeOptions Limits(int bytes, long icc) => new(bytes, 100, 100, 10000, 2, true, true,
    long.MaxValue, icc, false, true);
static void Rejected(Action action)
{
    try { action(); }
    catch (InvalidDataException error) when (error.Message.Contains("ICC") && error.Message.Contains("exceeds")) { return; }
    throw new InvalidOperationException("ICC storage budget did not reject before native decoding");
}

string folder = Path.GetFullPath(args[0]);
using var audit = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(folder, "audit.json")));
var outputs = new List<object>();
int rejects = 0;
foreach (JsonElement fixture in audit.RootElement.GetProperty("fixtures").EnumerateArray())
{
    string name = fixture.GetProperty("file").GetString()!;
    byte[] encoded = File.ReadAllBytes(Path.Combine(folder, name));
    Require(Sha(encoded) == fixture.GetProperty("sha256").GetString(), "Fixture digest differs");
    ImageIdentifyResult facts = Codec.Identify(encoded);
    long icc = fixture.GetProperty("iccBytes").GetInt64();
    int depth = fixture.GetProperty("bitDepth").GetInt32();
    Require(facts.IsIccProfileSizeKnown && facts.IccProfileBytes == icc, "ICC stored size differs");
    Require(!facts.IsMetadataSizeKnown && facts.IsFrameCountKnown && facts.FrameCount == 2, "Metadata/page scope differs");
    Require(facts.IsPixelFormatKnown && facts.BitDepth == depth && facts.ChannelCount == 3, "Encoded pixel facts differ");
    if (icc != 0)
    {
        Require(icc == 1176, "Two stored 588-byte profiles required");
        ImageDecodeOptions over = Limits(encoded.Length, icc - 1);
        Rejected(() => { using Mat image = Codec.ImDecode(encoded, over); }); rejects++;
        Rejected(() => { using Mat image = Codec.ImDecode(new ReadOnlySpan<byte>(encoded), over); }); rejects++;
        using (var stream = new MemoryStream(encoded))
        {
            Rejected(() => { using Mat image = Codec.ImDecode(stream, over); }); rejects++;
            Require(stream.Position == 0, "Seek position changed after rejection");
        }
        using (var stream = new ShortReadStream(encoded))
        {
            Rejected(() => { using Mat image = Codec.ImDecode(stream, over); }); rejects++;
            Require(stream.BytesRead == encoded.Length, "Non-seekable read boundary differs");
        }
    }
    using Mat decoded = Codec.ImDecode(encoded, Limits(encoded.Length, 1176), ImreadModes.Unchanged);
    Require(decoded.Rows == 3 && decoded.Cols == 4 && decoded.Type == (depth == 8 ? MatType.CV_8UC3 : MatType.CV_16UC3), "Native TIFF geometry/type differs");
    byte[] pixels = new byte[decoded.ByteLength]; decoded.CopyTo(pixels);
    byte[] expected = File.ReadAllBytes(Path.Combine(folder, fixture.GetProperty("expectedBgr").GetString()!));
    Require(pixels.SequenceEqual(expected) && Sha(pixels) == fixture.GetProperty("pixelSha256").GetString(), "Native pixels differ from independent TIFF decode");
    outputs.Add(new { fixture = name, encodedSha256 = Sha(encoded), pixelSha256 = Sha(pixels), rows = decoded.Rows, columns = decoded.Cols, bitDepth = depth, iccBytes = icc });
}
Require(outputs.Count == 8 && rejects == 16, "Complete fixture/rejection matrix required");
var native = Process.GetCurrentProcess().Modules.Cast<ProcessModule>()
    .Where(m => m.ModuleName!.Equals("JYPPX.OpenCV.Native.dll", StringComparison.OrdinalIgnoreCase) || m.ModuleName.StartsWith("opencv_", StringComparison.OrdinalIgnoreCase))
    .Select(m => new { path = Path.GetFullPath(m.FileName), sha256 = Sha(File.ReadAllBytes(m.FileName)) }).OrderBy(m => m.path, StringComparer.Ordinal).ToArray();
Require(native.Length >= 3 && native.All(m => m.path.StartsWith(Path.GetFullPath(AppContext.BaseDirectory), StringComparison.OrdinalIgnoreCase)), "Native payload loaded outside consumer output");
Console.WriteLine(JsonSerializer.Serialize(new { status = "passed", framework = System.Runtime.InteropServices.RuntimeInformation.FrameworkDescription,
    preNativeRejections = rejects, decoded = outputs, native, apiSha256 = Sha(File.ReadAllBytes(typeof(Mat).Assembly.Location)) }));

sealed class ShortReadStream(byte[] data) : MemoryStream(data, false)
{
    public int BytesRead { get; private set; }
    public override bool CanSeek => false;
    public override int Read(byte[] buffer, int offset, int count)
    {
        int read = base.Read(buffer, offset, Math.Min(count, 3)); BytesRead += read; return read;
    }
}
