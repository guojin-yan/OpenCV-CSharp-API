using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.VideoIO;

static void Require(bool ok, string message) { if (!ok) throw new InvalidOperationException(message); }
static string Sha(byte[] bytes) { using var sha = SHA256.Create(); return BitConverter.ToString(sha.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant(); }
static async Task Until(Func<bool> predicate)
{
    var clock = Stopwatch.StartNew();
    while (!predicate()) { if (clock.Elapsed > TimeSpan.FromSeconds(10)) throw new TimeoutException("Preview consumer deadline exceeded."); await Task.Delay(1); }
}
static byte[] Pixels(VideoFrame frame)
{
    Mat image = frame.Image;
    Require(image.Rows == 24 && image.Cols == 32 && image.Type == MatType.CV_8UC3, "Video frame type/geometry differs");
    byte[] pixels = new byte[image.ByteLength]; image.CopyTo(pixels);
    int i = checked((int)frame.Index); byte[] expected = [(byte)(10 + i * 20), (byte)(30 + i * 10), (byte)(200 - i * 15)];
    for (int p = 0; p < pixels.Length; ++p) Require(Math.Abs(pixels[p] - expected[p % 3]) <= 5, "Frame order or MJPEG pixels differ");
    return pixels;
}
static void Release(VideoFrame frame)
{
    Mat image = frame.Image; frame.Dispose(); frame.Dispose(); Require(image.IsDisposed, "Frame did not release its Mat");
    try { _ = frame.Image; } catch (ObjectDisposedException) { return; }
    throw new InvalidOperationException("Released frame still exposes an image");
}

Require(System.Runtime.InteropServices.RuntimeInformation.IsOSPlatform(System.Runtime.InteropServices.OSPlatform.Linux), "This consumer measures native Linux execution only");
string nativeOpenCvVersion = JYPPX.OpenCvSharp.OpenCvSharpBuildInfo.GetNativeOpenCvVersion();
int nativeAbiVersion = JYPPX.OpenCvSharp.OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion();
Require(nativeOpenCvVersion == "5.1.0" && nativeAbiVersion == 1, "The loaded native OpenCV/ABI identity differs");
string fixtures = Path.GetFullPath(args[0]); string profile = args[1];
Require(profile == "full" || profile == "mini", "Unknown profile");
string path = Path.Combine(fixtures, "eight-frames.avi"); string broken = Path.Combine(fixtures, "bad-second-frame.avi");
Require(Sha(File.ReadAllBytes(path)) == "ca85f1bde06a882ce34d21ff3d7bc294fc33961f5a512d6b6f563c5d79234157", "Original fixture bytes differ");
var rows = new List<object>();
foreach (VideoFrameQueuePolicy policy in Enum.GetValues(typeof(VideoFrameQueuePolicy)).Cast<VideoFrameQueuePolicy>())
{
    await using var reader = VideoFileFrameReader.Open(path, new VideoFrameReaderOptions(2, policy));
    var frames = reader.GetAsyncEnumerator();
    if (policy != VideoFrameQueuePolicy.Block) await Until(() => reader.DroppedFrames == 6 || reader.Error != null);
    var retained = new List<VideoFrame>(); var indices = new List<long>();
    long lastTimestamp = 0;
    try
    {
        while (await frames.MoveNextAsync())
        {
            var frame = frames.Current; Require(frame.DecodedTimestamp >= lastTimestamp && frame.PositionMilliseconds is >= 0, "Reported timestamps differ");
            lastTimestamp = frame.DecodedTimestamp; _ = Pixels(frame); retained.Add(frame); indices.Add(frame.Index);
        }
    }
    finally { await frames.DisposeAsync(); }
    await reader.WaitForShutdownAsync();
    long[] expected = policy == VideoFrameQueuePolicy.Block ? Enumerable.Range(0, 8).Select(i => (long)i).ToArray() :
        policy == VideoFrameQueuePolicy.DropOldest ? [6, 7] : [0, 1];
    Require(indices.SequenceEqual(expected), "Public queue policy differs");
    Require(reader.EndReason == VideoFrameEndReason.Eof && reader.Error == null && !reader.IsShutdownPending, "Known indexed-file EOF/cleanup differs");
    Require(reader.ProducedFrames == 8 && reader.YieldedFrames == expected.Length && reader.DroppedFrames == 8 - expected.Length && reader.DiscardedFrames == 0,
        "Public frame accounting differs");
    var hashes = retained.Select(f => new { f.Index, pixelSha256 = Sha(Pixels(f)), f.PositionMilliseconds, f.DecodedTimestamp }).ToArray();
    foreach (VideoFrame frame in retained) Release(frame);
    rows.Add(new { policy = policy.ToString(), reader.ProducedFrames, reader.YieldedFrames, reader.DroppedFrames, reader.DiscardedFrames,
        reason = reader.EndReason.ToString(), frames = hashes, ownershipSurvivedCaptureDisposal = true });
}

int stressFrames = 0;
for (int session = 0; session < 32; ++session)
{
    await using var reader = VideoFileFrameReader.Open(path, new VideoFrameReaderOptions(2));
    int count = 0;
    await foreach (VideoFrame frame in reader)
    {
        _ = Pixels(frame); Release(frame); ++count;
        if ((session & 1) == 0) break;
    }
    await reader.DisposeAsync(); await reader.WaitForShutdownAsync();
    Require(count == ((session & 1) == 0 ? 1 : 8), "Public stress frame count differs");
    Require(reader.EndReason == ((session & 1) == 0 ? VideoFrameEndReason.Cancelled : VideoFrameEndReason.Eof), "Public early-stop/EOF reason differs");
    Require(!reader.IsShutdownPending && reader.ProducedFrames == reader.YieldedFrames + reader.DroppedFrames + reader.DiscardedFrames, "Public stress owners did not close");
    stressFrames += count;
}
Require(stressFrames == 144, "Public complete/early-stop stress coverage differs");
rows.Add(new { stressSessions = 32, earlyStops = 16, completeReads = 16, frameValidations = stressFrames });

await using (var reader = VideoFileFrameReader.Open(broken))
{
    var frames = reader.GetAsyncEnumerator(); VideoFrameReadException? observed = null; int delivered = 0;
    try
    {
        while (await frames.MoveNextAsync()) { _ = Pixels(frames.Current); Release(frames.Current); ++delivered; }
    }
    catch (VideoFrameReadException error) { observed = error; }
    finally { await frames.DisposeAsync(); }
    await reader.WaitForShutdownAsync();
    Require(observed != null && observed.EndReason == VideoFrameEndReason.DecodeError && reader.EndReason == VideoFrameEndReason.DecodeError &&
        ReferenceEquals(reader.Error, observed) && !reader.IsShutdownPending && delivered <= 1, "Corrupt indexed JPEG was confused with EOF");
    rows.Add(new { corruptedFrameFailure = observed!.GetType().FullName, reason = reader.EndReason.ToString(), firstFramesDelivered = delivered,
        fixtureSha256 = Sha(File.ReadAllBytes(broken)), cleanupComplete = true });
}

using (var cancel = new CancellationTokenSource())
{
    cancel.Cancel(); await using var reader = VideoFileFrameReader.Open(path);
    var frames = reader.GetAsyncEnumerator(cancel.Token); bool cancelled = false;
    try { await frames.MoveNextAsync(); }
    catch (OperationCanceledException error) { cancelled = error.CancellationToken == cancel.Token; }
    await frames.DisposeAsync(); await reader.WaitForShutdownAsync();
    Require(cancelled && reader.EndReason == VideoFrameEndReason.Cancelled && reader.ProducedFrames == 0, "Public token identity or lazy cancellation differs");
    rows.Add(new { preCancelled = true, tokenIdentityPreserved = true, framesProduced = reader.ProducedFrames });
}
Require(typeof(VideoFileFrameReader).IsPublic && typeof(VideoFrame).IsPublic && typeof(Program).Assembly.GetName().Name != "OpenCvSharp.Tests", "Consumer must use the public package surface");
var native = Process.GetCurrentProcess().Modules.Cast<ProcessModule>()
    .Where(m => m.ModuleName!.StartsWith("libJYPPX.OpenCV.Native.so", StringComparison.Ordinal) || m.ModuleName.StartsWith("libopencv_", StringComparison.Ordinal))
    .Select(m => new { path = Path.GetFullPath(m.FileName), sha256 = Sha(File.ReadAllBytes(m.FileName)) }).OrderBy(m => m.path, StringComparer.Ordinal).ToArray();
Require(native.Length >= 3 && native.All(m => m.path.StartsWith(Path.GetFullPath(AppContext.BaseDirectory), StringComparison.Ordinal)), "Native load path escaped consumer");
Console.WriteLine(JsonSerializer.Serialize(new { status = "passed", profile, framework = System.Runtime.InteropServices.RuntimeInformation.FrameworkDescription,
    runtimeVersion = Environment.Version.ToString(), apiSha256 = Sha(File.ReadAllBytes(typeof(Mat).Assembly.Location)),
    consumerAssemblyName = typeof(Program).Assembly.GetName().Name,
    consumerAssemblySha256 = Sha(File.ReadAllBytes(typeof(Program).Assembly.Location)), nativeOpenCvVersion, nativeAbiVersion,
    publicFilePreview = true, stableApiPromoted = false,
    nativeInterruptibilityProven = false, operatingSystem = System.Runtime.InteropServices.RuntimeInformation.OSDescription,
    processArchitecture = System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture.ToString(), fixtureSha256 = Sha(File.ReadAllBytes(path)), rows, native }));
