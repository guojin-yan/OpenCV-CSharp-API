using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.VideoIO;

static void Require(bool ok, string message) { if (!ok) throw new InvalidOperationException(message); }
static string Sha(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
static byte[] Pixels(OwnedVideoFrame frame)
{
    Mat image = frame.Image;
    Require(image.Rows == 24 && image.Cols == 32 && image.Type == MatType.CV_8UC3, "Frame geometry/type differs");
    byte[] pixels = new byte[image.ByteLength]; image.CopyTo(pixels);
    int i = checked((int)frame.Index);
    byte[] expected = [(byte)(10 + i * 20), (byte)(30 + i * 10), (byte)(200 - i * 15)];
    for (int p = 0; p < pixels.Length; ++p)
        Require(Math.Abs(pixels[p] - expected[p % 3]) <= 5, "MJPEG frame order/colour differs");
    return pixels;
}
static void Release(OwnedVideoFrame frame)
{
    Mat image = frame.Image; frame.Dispose(); frame.Dispose();
    Require(image.IsDisposed, "Owned Mat was not released");
    try { _ = frame.Image; }
    catch (ObjectDisposedException) { return; }
    throw new InvalidOperationException("Disposed frame still exposes its Mat");
}

string folder = Path.GetFullPath(args[0]); string profile = args[1];
Directory.CreateDirectory(folder);
string path = Path.Combine(folder, "eight-frames.avi");
var rows = new List<object>();
Require(profile == "full" || profile == "mini", "Unknown runtime profile");
{
    if (!File.Exists(path))
    {
        using var writer = new VideoWriter(path, VideoCaptureAPIs.OpenCVMjpeg, VideoWriter.FourCC("MJPG"), 8, new Size(32, 24));
        Require(writer.IsOpened, "CV_MJPEG writer did not open");
        for (int i = 0; i < 8; ++i)
        {
            using var image = new Mat(24, 32, MatType.CV_8UC3, new Scalar(10 + i * 20, 30 + i * 10, 200 - i * 15));
            writer.Write(image);
        }
    }
    foreach (AsyncVideoQueuePolicy policy in Enum.GetValues<AsyncVideoQueuePolicy>())
    {
        var reader = (AsyncVideoEnumerator<OwnedVideoFrame>)AsyncFileVideoPrototype.Open(path,
            new AsyncVideoOptions(2, policy)).GetAsyncEnumerator();
        if (policy != AsyncVideoQueuePolicy.Block) await reader.ProducerCompletion.WaitAsync(TimeSpan.FromSeconds(10));
        var owned = new List<OwnedVideoFrame>();
        var indices = new List<long>();
        long previousTimestamp = 0;
        while (await reader.MoveNextAsync())
        {
            OwnedVideoFrame frame = reader.Current;
            Require(frame.DecodedTimestamp >= previousTimestamp, "Decode timestamps decreased");
            Require(frame.PositionMilliseconds is >= 0, "CV_MJPEG position was not reported");
            previousTimestamp = frame.DecodedTimestamp;
            owned.Add(frame); indices.Add(frame.Index); _ = Pixels(frame);
        }
        await reader.DisposeAsync();
        Require(reader.EndReason == AsyncVideoEndReason.NoFrame && !reader.IsShutdownPending, "False-read or shutdown state differs");
        long[] expected = policy == AsyncVideoQueuePolicy.Block ? Enumerable.Range(0, 8).Select(i => (long)i).ToArray() :
            policy == AsyncVideoQueuePolicy.DropOldest ? [6, 7] : [0, 1];
        Require(indices.SequenceEqual(expected), "Bounded queue/drop policy differs");
        Require(reader.Produced == 8 && reader.Yielded + reader.Dropped + reader.Discarded == 8, "Frame ownership accounting differs");
        // All yielded Mats must survive the capture's release and later reads independently.
        var hashes = owned.Select(frame => new { frame.Index, pixelSha256 = Sha(Pixels(frame)), frame.PositionMilliseconds, frame.DecodedTimestamp }).ToArray();
        foreach (OwnedVideoFrame frame in owned) Release(frame);
        rows.Add(new { policy = policy.ToString(), reader.Produced, reader.Yielded, reader.Dropped, reader.Discarded,
            reason = reader.EndReason.ToString(), frames = hashes, ownershipSurvivedCaptureDisposal = true });
    }
    int stress = 32;
    for (int run = 0; run < stress; ++run)
    {
        var reader = (AsyncVideoEnumerator<OwnedVideoFrame>)AsyncFileVideoPrototype.Open(path, new AsyncVideoOptions(2)).GetAsyncEnumerator();
        int frames = 0;
        try
        {
            while (await reader.MoveNextAsync())
            {
                _ = Pixels(reader.Current); Release(reader.Current); ++frames;
                if ((run & 1) == 0) break;
            }
        }
        finally { await reader.DisposeAsync(); }
        Require(frames == ((run & 1) == 0 ? 1 : 8), "Stress frame count differs");
        Require(!reader.IsShutdownPending && reader.Produced == reader.Yielded + reader.Dropped + reader.Discarded, "Stress ownership did not close");
    }
    rows.Add(new { stressSessions = stress, earlyStops = 16, completeReads = 16, frameValidations = 144 });
}
Require(!typeof(AsyncFileVideoPrototype).IsPublic && !typeof(OwnedVideoFrame).IsPublic, "Prototype became public");
var native = Process.GetCurrentProcess().Modules.Cast<ProcessModule>()
    .Where(m => m.ModuleName!.Equals("JYPPX.OpenCV.Native.dll", StringComparison.OrdinalIgnoreCase) || m.ModuleName.StartsWith("opencv_", StringComparison.OrdinalIgnoreCase))
    .Select(m => new { path = Path.GetFullPath(m.FileName), sha256 = Sha(File.ReadAllBytes(m.FileName)) }).OrderBy(m => m.path, StringComparer.Ordinal).ToArray();
Require(native.Length >= 3 && native.All(m => m.path.StartsWith(Path.GetFullPath(AppContext.BaseDirectory), StringComparison.OrdinalIgnoreCase)), "Native libraries loaded outside this package consumer");
Console.WriteLine(JsonSerializer.Serialize(new { status = "passed", profile, framework = System.Runtime.InteropServices.RuntimeInformation.FrameworkDescription,
    fixtureSha256 = Sha(File.ReadAllBytes(path)), rows, native, apiSha256 = Sha(File.ReadAllBytes(typeof(Mat).Assembly.Location)),
    packagedInternalPrototype = true, publicApiPromoted = false, nativeInterruptibilityProven = false }));
