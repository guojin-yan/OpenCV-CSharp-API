using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using JYPPX.OpenCvSharp.VideoIO;

namespace OpenCvSharp.Tests.VideoIO;

public class VideoFileFrameReaderTests
{
    private static readonly TimeSpan Deadline = TimeSpan.FromSeconds(10);
    private static TaskCompletionSource<bool> Signal() => new(TaskCreationOptions.RunContinuationsAsynchronously);

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(8)]
    public void Exact_index_completion_is_EOF_without_an_extra_backend_read(int count)
    {
        var source = new CountSource(count);
        var bounded = new CountedVideoFileSource<Frame>(source, count);
        var owned = new List<Frame>();
        for (int i = 0; i < count; ++i)
        {
            AsyncVideoRead<Frame> read = bounded.Read(default);
            Assert.NotNull(read.Frame); owned.Add(read.Frame!);
        }
        Assert.Equal(AsyncVideoEndReason.Eof, bounded.Read(default).EndReason);
        Assert.Equal(AsyncVideoEndReason.Eof, bounded.Read(default).EndReason);
        Assert.Equal(count, source.ReadCalls);
        bounded.Dispose();
        Assert.Equal(1, source.DisposeCalls);
        Assert.All(owned, frame => { Assert.Equal(0, frame.DisposeCalls); frame.Dispose(); });
    }

    [Theory]
    [InlineData(0, 1)]
    [InlineData(1, 2)]
    [InlineData(7, 8)]
    public void Early_false_read_is_a_decode_error_not_EOF(int actual, int expected)
    {
        var source = new CountSource(actual);
        using var bounded = new CountedVideoFileSource<Frame>(source, expected);
        for (int i = 0; i < actual; ++i) bounded.Read(default).Frame!.Dispose();
        var error = Assert.Throws<VideoFrameReadException>(() => bounded.Read(default));
        Assert.Equal(VideoFrameEndReason.DecodeError, error.EndReason);
        Assert.Equal(actual + 1, source.ReadCalls);
    }

    [Theory]
    [InlineData(double.NaN)]
    [InlineData(double.PositiveInfinity)]
    [InlineData(double.NegativeInfinity)]
    [InlineData(-1)]
    [InlineData(0.5)]
    [InlineData(9007199254740992d)]
    public void Unknown_or_inexact_backend_index_count_fails_closed(double count)
    {
        var error = Assert.Throws<VideoFrameReadException>(() => CountedVideoFileSource<Frame>.ValidateFrameCount(count));
        Assert.Equal(VideoFrameEndReason.BackendError, error.EndReason);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(8)]
    [InlineData(9007199254740991d)]
    public void Exact_index_count_validation_preserves_the_reported_integer(double count) =>
        Assert.Equal((long)count, CountedVideoFileSource<Frame>.ValidateFrameCount(count));

    [Fact]
    public void Counted_source_preserves_cancellation_and_original_error()
    {
        using var cancel = new CancellationTokenSource(); cancel.Cancel();
        using var source = new CountedVideoFileSource<Frame>(new CountSource(0), 0);
        var error = Assert.ThrowsAny<OperationCanceledException>(() => source.Read(cancel.Token));
        Assert.Equal(cancel.Token, error.CancellationToken);
        var original = new IOException("controlled read error");
        using var failing = new CountedVideoFileSource<Frame>(new CountSource(0, original), 1);
        Assert.Same(original, Assert.Throws<IOException>(() => failing.Read(default)));
    }

    [Fact]
    public async Task Public_reader_empty_source_reports_explicit_EOF_and_has_single_use_ownership()
    {
        var source = new EmptyOwnedSource();
        var reader = new VideoFileFrameReader(() => source, new VideoFrameReaderOptions());
        Assert.Equal(VideoFrameEndReason.None, reader.EndReason);
        Assert.Null(reader.Error); Assert.False(reader.IsShutdownPending);
        await Assert.ThrowsAsync<InvalidOperationException>(() => reader.WaitForShutdownAsync());
        var enumerator = reader.GetAsyncEnumerator();
        Assert.Throws<InvalidOperationException>(() => enumerator.Current);
        Assert.Throws<InvalidOperationException>(() => reader.GetAsyncEnumerator());
        Assert.False(await enumerator.MoveNextAsync());
        Assert.Equal(VideoFrameEndReason.Eof, reader.EndReason);
        await enumerator.DisposeAsync(); await reader.DisposeAsync();
        await reader.WaitForShutdownAsync().WaitAsync(Deadline);
        Assert.False(reader.IsShutdownPending); Assert.Equal(0, reader.ProducedFrames + reader.YieldedFrames + reader.DroppedFrames + reader.DiscardedFrames);
        Assert.Equal(1, source.DisposeCalls);
        Assert.Throws<ObjectDisposedException>(() => reader.GetAsyncEnumerator());
    }

    [Fact]
    public async Task Public_dispose_before_start_never_opens_a_source()
    {
        int opens = 0;
        var reader = new VideoFileFrameReader(() => { ++opens; return new EmptyOwnedSource(); }, new VideoFrameReaderOptions());
        await reader.DisposeAsync(); await reader.DisposeAsync(); await reader.WaitForShutdownAsync();
        Assert.Equal(0, opens); Assert.Equal(VideoFrameEndReason.None, reader.EndReason);
    }

    [Fact]
    public async Task Public_reader_preserves_classified_failure_and_original_exception()
    {
        var original = new VideoFrameReadException(VideoFrameEndReason.DecodeError, "controlled indexed-frame failure");
        var source = new EmptyOwnedSource { ReadOverride = _ => throw original };
        var reader = new VideoFileFrameReader(() => source, new VideoFrameReaderOptions());
        var enumerator = reader.GetAsyncEnumerator();
        Assert.Same(original, await Record.ExceptionAsync(() => enumerator.MoveNextAsync().AsTask()));
        Assert.Equal(VideoFrameEndReason.DecodeError, reader.EndReason); Assert.Same(original, reader.Error);
        await reader.DisposeAsync(); await reader.WaitForShutdownAsync();
        Assert.Equal(1, source.DisposeCalls);
    }

    [Fact]
    public async Task Public_cancellation_token_is_preserved_and_queued_delivery_stops()
    {
        using var cancel = new CancellationTokenSource();
        var entered = Signal();
        var source = new EmptyOwnedSource { ReadOverride = token =>
        {
            entered.TrySetResult(true); token.WaitHandle.WaitOne(); token.ThrowIfCancellationRequested(); return default;
        }};
        var reader = new VideoFileFrameReader(() => source, new VideoFrameReaderOptions());
        var enumerator = reader.GetAsyncEnumerator(cancel.Token);
        Task<bool> move = enumerator.MoveNextAsync().AsTask();
        await entered.Task.WaitAsync(Deadline); cancel.Cancel();
        var error = await Assert.ThrowsAnyAsync<OperationCanceledException>(() => move.WaitAsync(Deadline));
        Assert.Equal(cancel.Token, error.CancellationToken);
        await reader.DisposeAsync(); await reader.WaitForShutdownAsync();
        Assert.Equal(VideoFrameEndReason.Cancelled, reader.EndReason); Assert.Equal(1, source.DisposeCalls);
    }

    [Fact]
    public async Task Public_shutdown_wait_cancellation_does_not_release_a_blocked_source()
    {
        using var release = new ManualResetEventSlim();
        var entered = Signal();
        var source = new EmptyOwnedSource { ReadOverride = _ => { entered.TrySetResult(true); release.Wait(); return AsyncVideoRead<OwnedVideoFrame>.End(AsyncVideoEndReason.Eof); } };
        var reader = new VideoFileFrameReader(() => source, new VideoFrameReaderOptions(shutdownTimeout: TimeSpan.FromMilliseconds(40)));
        var enumerator = reader.GetAsyncEnumerator(); Task<bool> move = enumerator.MoveNextAsync().AsTask();
        try
        {
            await entered.Task.WaitAsync(Deadline);
            await Assert.ThrowsAsync<TimeoutException>(() => reader.DisposeAsync().AsTask().WaitAsync(Deadline));
            Assert.True(reader.IsShutdownPending); Assert.Equal(0, source.DisposeCalls);
            using var waitCancel = new CancellationTokenSource(); waitCancel.Cancel();
            var error = await Assert.ThrowsAnyAsync<OperationCanceledException>(() => reader.WaitForShutdownAsync(waitCancel.Token));
            Assert.Equal(waitCancel.Token, error.CancellationToken); Assert.Equal(0, source.DisposeCalls);
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => move.WaitAsync(Deadline));
        }
        finally { release.Set(); await reader.WaitForShutdownAsync().WaitAsync(Deadline); }
        Assert.False(reader.IsShutdownPending); Assert.Equal(1, source.DisposeCalls);
    }

    [Fact]
    public async Task Late_source_failure_remains_observable_after_shutdown_timeout()
    {
        using var release = new ManualResetEventSlim();
        var entered = Signal(); var original = new IOException("controlled late source error");
        var source = new EmptyOwnedSource { ReadOverride = _ => { entered.TrySetResult(true); release.Wait(); throw original; } };
        var reader = new VideoFileFrameReader(() => source, new VideoFrameReaderOptions(shutdownTimeout: TimeSpan.FromMilliseconds(40)));
        var enumerator = reader.GetAsyncEnumerator(); Task<bool> move = enumerator.MoveNextAsync().AsTask();
        try
        {
            await entered.Task.WaitAsync(Deadline);
            await Assert.ThrowsAsync<TimeoutException>(() => reader.DisposeAsync().AsTask());
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => move.WaitAsync(Deadline));
        }
        finally { release.Set(); await reader.WaitForShutdownAsync().WaitAsync(Deadline); }
        Assert.Same(original, reader.Error); Assert.Equal(VideoFrameEndReason.BackendError, reader.EndReason);
        Assert.Equal(1, source.DisposeCalls); Assert.False(reader.IsShutdownPending);
    }

    [Fact]
    public async Task Concurrent_public_dispose_and_shutdown_wait_share_one_completion()
    {
        for (int i = 0; i < 64; ++i)
        {
            var entered = Signal();
            var source = new EmptyOwnedSource { ReadOverride = token => { entered.TrySetResult(true); token.WaitHandle.WaitOne(); token.ThrowIfCancellationRequested(); return default; } };
            var reader = new VideoFileFrameReader(() => source, new VideoFrameReaderOptions());
            var enumerator = reader.GetAsyncEnumerator(); Task<bool> move = enumerator.MoveNextAsync().AsTask();
            await entered.Task.WaitAsync(Deadline);
            Task stop = Task.Run(async () => await reader.DisposeAsync());
            while (!reader.IsShutdownPending && !stop.IsCompleted) await Task.Yield();
            await stop.WaitAsync(Deadline); await reader.WaitForShutdownAsync().WaitAsync(Deadline);
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => move);
            Assert.Equal(1, source.DisposeCalls); Assert.False(reader.IsShutdownPending);
        }
    }

    [Fact]
    public async Task Concurrent_public_MoveNext_is_rejected_without_losing_the_pending_read()
    {
        var entered = Signal();
        var source = new EmptyOwnedSource { ReadOverride = token => { entered.TrySetResult(true); token.WaitHandle.WaitOne(); token.ThrowIfCancellationRequested(); return default; } };
        var reader = new VideoFileFrameReader(() => source, new VideoFrameReaderOptions());
        var frames = reader.GetAsyncEnumerator(); Task<bool> pending = frames.MoveNextAsync().AsTask();
        await entered.Task.WaitAsync(Deadline);
        await Assert.ThrowsAsync<InvalidOperationException>(() => frames.MoveNextAsync().AsTask());
        await reader.DisposeAsync(); await reader.WaitForShutdownAsync();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => pending);
        Assert.Equal(1, source.DisposeCalls);
    }

    [Fact]
    public void Public_options_are_immutable_and_invalid_limits_fail_before_native_entry()
    {
        var defaults = new VideoFrameReaderOptions();
        Assert.Equal(4, defaults.Capacity); Assert.Equal(VideoFrameQueuePolicy.Block, defaults.QueuePolicy);
        Assert.Equal(TimeSpan.FromSeconds(2), defaults.ShutdownTimeout);
        Assert.Throws<ArgumentOutOfRangeException>(() => new VideoFrameReaderOptions(0));
        Assert.Throws<ArgumentOutOfRangeException>(() => new VideoFrameReaderOptions(4097));
        Assert.Throws<ArgumentOutOfRangeException>(() => new VideoFrameReaderOptions(queuePolicy: (VideoFrameQueuePolicy)3));
        Assert.Throws<ArgumentOutOfRangeException>(() => new VideoFrameReaderOptions(shutdownTimeout: TimeSpan.Zero));
        Assert.Throws<ArgumentOutOfRangeException>(() => new VideoFrameReaderOptions(shutdownTimeout: TimeSpan.FromMinutes(2)));
        Assert.Throws<ArgumentNullException>(() => VideoFileFrameReader.Open(null!));
        Assert.Throws<FileNotFoundException>(() => VideoFileFrameReader.Open(Path.Combine(Path.GetTempPath(), Guid.NewGuid()+".avi")));
        Assert.Throws<ArgumentOutOfRangeException>(() => new CountedVideoFileSource<Frame>(new CountSource(0), -1));
        Assert.Throws<ArgumentNullException>(() => new CountedVideoFileSource<Frame>(null!, 0));
    }

    private sealed class Frame : IDisposable
    {
        internal int DisposeCalls;
        public void Dispose() { ++DisposeCalls; }
    }
    private sealed class CountSource(int count, Exception? error = null) : IAsyncVideoSource<Frame>
    {
        internal int ReadCalls, DisposeCalls;
        public AsyncVideoRead<Frame> Read(CancellationToken token)
        {
            ++ReadCalls; if (error != null) throw error;
            return ReadCalls <= count ? AsyncVideoRead<Frame>.Success(new Frame()) : AsyncVideoRead<Frame>.End(AsyncVideoEndReason.NoFrame);
        }
        public void Dispose() { ++DisposeCalls; }
    }
    private sealed class EmptyOwnedSource : IAsyncVideoSource<OwnedVideoFrame>
    {
        internal Func<CancellationToken, AsyncVideoRead<OwnedVideoFrame>>? ReadOverride;
        internal int DisposeCalls;
        public AsyncVideoRead<OwnedVideoFrame> Read(CancellationToken token) => ReadOverride?.Invoke(token) ?? AsyncVideoRead<OwnedVideoFrame>.End(AsyncVideoEndReason.Eof);
        public void Dispose() { Interlocked.Increment(ref DisposeCalls); }
    }
}
