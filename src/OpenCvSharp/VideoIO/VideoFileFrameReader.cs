#if NETCOREAPP3_1_OR_GREATER
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using JYPPX.OpenCvSharp.Core;

namespace JYPPX.OpenCvSharp.VideoIO
{
    /// <summary>Preview bounded async reader for an existing local CV_MJPEG video file.</summary>
    /// <remarks>Available on netcoreapp3.1 and .NET 5–10. One dedicated producer owns open/read/release.
    /// Each yielded frame belongs to the consumer. Native reads are synchronous; shutdown may time out
    /// while cleanup retains its owners. Camera/network and arbitrary backend support require separate validation.</remarks>
    public sealed class VideoFileFrameReader : IAsyncEnumerable<VideoFrame>, IAsyncDisposable
    {
        private readonly AsyncVideoPrototype<OwnedVideoFrame> sequence;
        private readonly object gate = new object();
        private AsyncVideoEnumerator<OwnedVideoFrame>? active;
        private Task? disposal;
        private bool closed;
        private VideoFileFrameReader(string path, VideoFrameReaderOptions options)
        {
            sequence = new AsyncVideoPrototype<OwnedVideoFrame>(() => OpenSource(path), options.InternalOptions);
        }
        internal VideoFileFrameReader(Func<IAsyncVideoSource<OwnedVideoFrame>> factory, VideoFrameReaderOptions options)
        { sequence = new AsyncVideoPrototype<OwnedVideoFrame>(factory, options.InternalOptions); }

        /// <summary>Creates a single-use reader; the native capture is opened lazily by its producer at enumeration.</summary>
        /// <param name="path">Existing local Motion JPEG AVI file. URLs, cameras and other codecs are outside this preview.</param>
        /// <param name="options">Queue and shutdown options, or null for bounded Block defaults.</param>
        /// <returns>A reader that owns its private capture and unclaimed frames.</returns>
        public static VideoFileFrameReader Open(string path, VideoFrameReaderOptions? options = null)
        {
            if (path == null) throw new ArgumentNullException(nameof(path));
            string fullPath = Path.GetFullPath(path);
            if (!File.Exists(fullPath)) throw new FileNotFoundException("The preview requires an existing local video file.", fullPath);
            return new VideoFileFrameReader(fullPath, options ?? new VideoFrameReaderOptions());
        }

        /// <summary>Starts the one producer/consumer enumeration. Each returned frame must be disposed by the consumer.</summary>
        public IAsyncEnumerator<VideoFrame> GetAsyncEnumerator(CancellationToken cancellationToken = default)
        {
            lock (gate)
            {
                if (closed) throw new ObjectDisposedException(nameof(VideoFileFrameReader));
                if (active != null) throw new InvalidOperationException("A file reader supports exactly one enumeration.");
                active = (AsyncVideoEnumerator<OwnedVideoFrame>)sequence.GetAsyncEnumerator(cancellationToken);
                return new Enumerator(this, active);
            }
        }
        /// <summary>Gets the observed terminal reason; a shutdown deadline timeout does not replace the source reason.</summary>
        public VideoFrameEndReason EndReason { get { lock (gate) return (VideoFrameEndReason)(active?.EndReason ?? AsyncVideoEndReason.None); } }
        /// <summary>Gets whether cancellation cleanup or an in-flight read still retains resources.</summary>
        public bool IsShutdownPending { get { lock (gate) return active?.IsShutdownPending ?? false; } }
        /// <summary>Gets the number of frames decoded by the producer.</summary>
        public long ProducedFrames { get { lock (gate) return active?.Produced ?? 0; } }
        /// <summary>Gets the number of frames handed to the consumer.</summary>
        public long YieldedFrames { get { lock (gate) return active?.Yielded ?? 0; } }
        /// <summary>Gets the number of unclaimed frames released by a drop policy.</summary>
        public long DroppedFrames { get { lock (gate) return active?.Dropped ?? 0; } }
        /// <summary>Gets the number of unclaimed frames released during cancellation or failure.</summary>
        public long DiscardedFrames { get { lock (gate) return active?.Discarded ?? 0; } }
        /// <summary>Gets the original recorded source/cleanup error, including an error arriving after a shutdown timeout.</summary>
        public Exception? Error { get { lock (gate) return active?.RecordedError; } }

        /// <summary>Stops delivery and releases unclaimed frames. A timeout leaves ongoing operations owning their resources.</summary>
        /// <remarks>Repeated reader/enumerator disposal shares the same result. Already yielded frames remain consumer-owned.</remarks>
        public ValueTask DisposeAsync()
        {
            TaskCompletionSource<bool>? completion = null;
            AsyncVideoEnumerator<OwnedVideoFrame>? reader = null;
            Task result;
            lock (gate)
            {
                closed = true;
                if (disposal == null)
                {
                    completion = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
                    disposal = completion.Task; reader = active;
                }
                result = disposal;
            }
            if (completion != null) _ = StopAsync(reader, completion);
            return new ValueTask(result);
        }
        private static async Task StopAsync(AsyncVideoEnumerator<OwnedVideoFrame>? reader, TaskCompletionSource<bool> completion)
        {
            try { if (reader != null) await reader.DisposeAsync().ConfigureAwait(false); completion.TrySetResult(true); }
            catch (Exception error) { completion.TrySetException(error); }
        }

        /// <summary>After disposal starts, waits for in-flight reads and cleanup to return, even if disposal timed out.</summary>
        /// <param name="cancellationToken">Cancels this wait; it does not abandon cleanup or free an active source.</param>
        /// <returns>A task completing when the source and unclaimed frame cleanup have finished. Inspect Error for late source errors.</returns>
        public async Task WaitForShutdownAsync(CancellationToken cancellationToken = default)
        {
            Task pending;
            lock (gate)
            {
                if (!closed) throw new InvalidOperationException("Begin disposal before waiting for shutdown.");
                pending = active?.PendingShutdown ?? Task.CompletedTask;
            }
            if (pending.IsCompleted) { cancellationToken.ThrowIfCancellationRequested(); await pending.ConfigureAwait(false); return; }
            var cancelled = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            using (cancellationToken.Register(() => cancelled.TrySetResult(true)))
            {
                if (await Task.WhenAny(pending, cancelled.Task).ConfigureAwait(false) != pending)
                    cancellationToken.ThrowIfCancellationRequested();
                await pending.ConfigureAwait(false);
            }
        }

        private sealed class Enumerator : IAsyncEnumerator<VideoFrame>
        {
            private readonly VideoFileFrameReader owner;
            private readonly AsyncVideoEnumerator<OwnedVideoFrame> reader;
            private VideoFrame? current;
            private int moving;
            internal Enumerator(VideoFileFrameReader owner, AsyncVideoEnumerator<OwnedVideoFrame> reader) { this.owner = owner; this.reader = reader; }
            public VideoFrame Current => current ?? throw new InvalidOperationException("No current frame.");
            public async ValueTask<bool> MoveNextAsync()
            {
                if (Interlocked.Exchange(ref moving, 1) != 0) throw new InvalidOperationException("Concurrent MoveNextAsync is not supported.");
                try
                {
                    current = null;
                    if (!await reader.MoveNextAsync().ConfigureAwait(false)) return false;
                    try { current = new VideoFrame(reader.Current); return true; }
                    catch { reader.Current.Dispose(); throw; }
                }
                finally { Volatile.Write(ref moving, 0); }
            }
            public ValueTask DisposeAsync() => owner.DisposeAsync();
        }

        private static IAsyncVideoSource<OwnedVideoFrame> OpenSource(string path)
        {
            // Deny Windows writes/deletion for the capture's lifetime. On other OSes
            // callers must also keep the input file unchanged; sharing modes are not
            // a cross-platform immutability or filesystem snapshot guarantee.
            var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            VideoCapture? capture = null;
            try
            {
                capture = new VideoCapture();
                if (!capture.Open(path, VideoCaptureAPIs.OpenCVMjpeg)) throw new IOException("The CV_MJPEG backend could not open the video file.");
                long count = CountedVideoFileSource<OwnedVideoFrame>.ValidateFrameCount(capture.Get(VideoCaptureProperties.FrameCount));
                if (count == 0) throw new VideoFrameReadException(VideoFrameEndReason.BackendError, "The opened CV_MJPEG backend reported no indexed frames.");
                return new CountedVideoFileSource<OwnedVideoFrame>(new MjpegSource(capture, file), count);
            }
            catch { try { capture?.Dispose(); } finally { file.Dispose(); } throw; }
        }
        private sealed class MjpegSource : IAsyncVideoSource<OwnedVideoFrame>
        {
            private readonly VideoCapture capture;
            private readonly FileStream file;
            private long index;
            internal MjpegSource(VideoCapture capture, FileStream file) { this.capture = capture; this.file = file; }
            public AsyncVideoRead<OwnedVideoFrame> Read(CancellationToken cancellationToken)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (!capture.TryRead(out Mat? image)) return AsyncVideoRead<OwnedVideoFrame>.End(AsyncVideoEndReason.NoFrame);
                try
                {
                    if (image!.Empty) throw new VideoFrameReadException(VideoFrameEndReason.DecodeError, "An indexed CV_MJPEG frame decoded to an empty image.");
                    cancellationToken.ThrowIfCancellationRequested();
                    double position = capture.Get(VideoCaptureProperties.PosMsec);
                    double? timestamp = double.IsNaN(position) || double.IsInfinity(position) || position < 0 ? (double?)null : position;
                    long next = checked(index + 1);
                    var frame = new OwnedVideoFrame(image, index, timestamp, Stopwatch.GetTimestamp());
                    index = next; image = null;
                    return AsyncVideoRead<OwnedVideoFrame>.Success(frame);
                }
                finally { image?.Dispose(); }
            }
            public void Dispose() { try { capture.Dispose(); } finally { file.Dispose(); } }
        }
    }
}
#endif
