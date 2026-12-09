#if NETCOREAPP3_1_OR_GREATER
using System;
using System.Diagnostics;
using System.IO;
using System.Threading;
using JYPPX.OpenCvSharp.Core;

namespace JYPPX.OpenCvSharp.VideoIO
{
    internal sealed class OwnedVideoFrame : IDisposable
    {
        private Mat? image;
        internal OwnedVideoFrame(Mat image, long index, double? positionMilliseconds, long decodedTimestamp)
        {
            this.image = image ?? throw new ArgumentNullException(nameof(image));
            Index = index; PositionMilliseconds = positionMilliseconds; DecodedTimestamp = decodedTimestamp;
        }
        internal Mat Image => Volatile.Read(ref image) ?? throw new ObjectDisposedException(nameof(OwnedVideoFrame));
        internal long Index { get; }
        internal double? PositionMilliseconds { get; }
        internal long DecodedTimestamp { get; }
        public void Dispose() => Interlocked.Exchange(ref image, null)?.Dispose();
    }

    internal static class AsyncFileVideoPrototype
    {
        internal static AsyncVideoPrototype<OwnedVideoFrame> Open(string path, AsyncVideoOptions? options = null)
        {
            if (path == null) throw new ArgumentNullException(nameof(path));
            string fullPath = Path.GetFullPath(path);
            if (!File.Exists(fullPath)) throw new FileNotFoundException("The async prototype requires an existing local video file.", fullPath);
            // Deliberately private capture: callers cannot read it concurrently, and open/read/
            // release all execute on one dedicated producer. This first adapter fixes CV_MJPEG.
            return new AsyncVideoPrototype<OwnedVideoFrame>(() => FileSource.Open(fullPath), options);
        }

        private sealed class FileSource : IAsyncVideoSource<OwnedVideoFrame>
        {
            private readonly VideoCapture capture;
            private long index;
            private FileSource(VideoCapture capture) { this.capture = capture; }
            internal static FileSource Open(string path)
            {
                var capture = new VideoCapture();
                try
                {
                    if (!capture.Open(path, VideoCaptureAPIs.OpenCVMjpeg))
                        throw new IOException("The CV_MJPEG backend could not open the video file.");
                    return new FileSource(capture);
                }
                catch { capture.Dispose(); throw; }
            }
            public AsyncVideoRead<OwnedVideoFrame> Read(CancellationToken cancellationToken)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (!capture.TryRead(out Mat? image))
                    // The synchronous API does not distinguish ordinary EOF from every false
                    // read. Preserve that ambiguity rather than manufacture an EOF or error.
                    return AsyncVideoRead<OwnedVideoFrame>.End(AsyncVideoEndReason.NoFrame);
                try
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    double position = capture.Get(VideoCaptureProperties.PosMsec);
                    double? timestamp = double.IsNaN(position) || double.IsInfinity(position) || position < 0 ? (double?)null : position;
                    long nextIndex = checked(index + 1);
                    var frame = new OwnedVideoFrame(image!, index, timestamp, Stopwatch.GetTimestamp());
                    index = nextIndex;
                    image = null;
                    return AsyncVideoRead<OwnedVideoFrame>.Success(frame);
                }
                finally { image?.Dispose(); }
            }
            public void Dispose() => capture.Dispose();
        }
    }
}
#endif
