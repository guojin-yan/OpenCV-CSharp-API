#if NETCOREAPP3_1_OR_GREATER
using System;
using System.Threading;

namespace JYPPX.OpenCvSharp.VideoIO
{
    // The fixed CV_MJPEG backend reports its parsed frame index length, rather than
    // a generic container's advisory frame-count field. Do not apply this rule to
    // arbitrary cameras, streams, or backends.
    internal sealed class CountedVideoFileSource<T> : IAsyncVideoSource<T> where T : class, IDisposable
    {
        private readonly IAsyncVideoSource<T> source;
        private readonly long expectedFrames;
        private long decoded;
        internal CountedVideoFileSource(IAsyncVideoSource<T> source, long expectedFrames)
        {
            this.source = source ?? throw new ArgumentNullException(nameof(source));
            if (expectedFrames < 0) throw new ArgumentOutOfRangeException(nameof(expectedFrames));
            this.expectedFrames = expectedFrames;
        }
        internal static long ValidateFrameCount(double value)
        {
            // Larger integer counts are not exactly representable by the query's double.
            if (double.IsNaN(value) || double.IsInfinity(value) || value < 0 ||
                value > 9007199254740991d || Math.Truncate(value) != value)
                throw new VideoFrameReadException(VideoFrameEndReason.BackendError, "The CV_MJPEG frame index count is not known exactly.");
            return (long)value;
        }
        public AsyncVideoRead<T> Read(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (decoded == expectedFrames) return AsyncVideoRead<T>.End(AsyncVideoEndReason.Eof);
            AsyncVideoRead<T> result = source.Read(cancellationToken);
            if (result.Frame == null)
                throw new VideoFrameReadException(VideoFrameEndReason.DecodeError,
                    "The CV_MJPEG backend stopped before every indexed frame was decoded.");
            ++decoded;
            return result;
        }
        public void Dispose() => source.Dispose();
    }
}
#endif
