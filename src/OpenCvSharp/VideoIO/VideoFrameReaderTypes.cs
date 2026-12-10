#if NETCOREAPP3_1_OR_GREATER
using System;
using System.IO;
using JYPPX.OpenCvSharp.Core;

namespace JYPPX.OpenCvSharp.VideoIO
{
    /// <summary>Preview policy for a full async file frame queue.</summary>
    public enum VideoFrameQueuePolicy
    {
        /// <summary>Wait for space, preserving every decoded frame.</summary>
        Block = 0,
        /// <summary>Dispose the oldest unclaimed queued frame before accepting a replacement.</summary>
        DropOldest = 1,
        /// <summary>Dispose the incoming frame, retaining the queued frames.</summary>
        DropNewest = 2
    }

    /// <summary>Observed terminal state of a preview async file reader.</summary>
    public enum VideoFrameEndReason
    {
        /// <summary>No terminal state has been observed.</summary>
        None = 0,
        /// <summary>Every frame in the fixed backend's reported file index was decoded.</summary>
        Eof = 1,
        /// <summary>A source stopped without proving EOF.</summary>
        NoFrame = 2,
        /// <summary>Cancellation or early disposal stopped delivery.</summary>
        Cancelled = 3,
        /// <summary>The source reported a timeout.</summary>
        Timeout = 4,
        /// <summary>The source reported disconnection.</summary>
        BackendDisconnected = 5,
        /// <summary>An indexed frame could not be decoded.</summary>
        DecodeError = 6,
        /// <summary>Opening, reading, or releasing the backend failed.</summary>
        BackendError = 7
    }

    /// <summary>Immutable preview options for <see cref="VideoFileFrameReader"/>.</summary>
    public sealed class VideoFrameReaderOptions
    {
        internal AsyncVideoOptions InternalOptions { get; }

        /// <summary>Creates bounded queue and shutdown options.</summary>
        /// <param name="capacity">Queued frame limit, from 1 to 4096. A producer may additionally own one pending frame.</param>
        /// <param name="queuePolicy">Action taken when the queue is full.</param>
        /// <param name="shutdownTimeout">Consumer shutdown deadline, greater than zero and at most one minute. Default: two seconds.</param>
        public VideoFrameReaderOptions(int capacity = 4, VideoFrameQueuePolicy queuePolicy = VideoFrameQueuePolicy.Block,
            TimeSpan? shutdownTimeout = null)
        {
            InternalOptions = new AsyncVideoOptions(capacity, (AsyncVideoQueuePolicy)queuePolicy, shutdownTimeout);
        }
        /// <summary>Gets the queued frame limit; this is not a native allocation or consumer retention limit.</summary>
        public int Capacity => InternalOptions.Capacity;
        /// <summary>Gets the full queue policy.</summary>
        public VideoFrameQueuePolicy QueuePolicy => (VideoFrameQueuePolicy)InternalOptions.Policy;
        /// <summary>Gets the shutdown deadline. It cannot interrupt a blocking native read.</summary>
        public TimeSpan ShutdownTimeout => InternalOptions.ShutdownTimeout;
    }

    /// <summary>One independently owned decoded frame from a preview async file reader.</summary>
    /// <remarks>The consumer must dispose each frame, including after early enumeration termination.</remarks>
    public sealed class VideoFrame : IDisposable
    {
        private readonly OwnedVideoFrame owned;
        internal VideoFrame(OwnedVideoFrame owned) { this.owned = owned; }
        /// <summary>Gets the owned image. It remains valid across later reads and capture release until this frame is disposed.</summary>
        public Mat Image => owned.Image;
        /// <summary>Gets the zero-based source index, including frames discarded by a drop policy.</summary>
        public long Index => owned.Index;
        /// <summary>Gets the backend-reported file position in milliseconds when finite and nonnegative.</summary>
        public double? PositionMilliseconds => owned.PositionMilliseconds;
        /// <summary>Gets the monotonic decode timestamp in <see cref="System.Diagnostics.Stopwatch"/> ticks.</summary>
        public long DecodedTimestamp => owned.DecodedTimestamp;
        /// <summary>Releases the owned image once. Repeated calls are harmless.</summary>
        public void Dispose() => owned.Dispose();
    }

    /// <summary>A classified file index or decode failure reported by the preview reader.</summary>
    public sealed class VideoFrameReadException : IOException
    {
        internal VideoFrameReadException(VideoFrameEndReason reason, string message) : base(message) { EndReason = reason; }
        /// <summary>Gets the observed failure classification.</summary>
        public VideoFrameEndReason EndReason { get; }
    }
}
#endif
