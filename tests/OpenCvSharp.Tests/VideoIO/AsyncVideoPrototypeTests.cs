using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Threading;
using System.Threading.Channels;
using System.Threading.Tasks;
using JYPPX.OpenCvSharp.VideoIO;

namespace OpenCvSharp.Tests.VideoIO;

public class AsyncVideoPrototypeTests
{
    private static readonly TimeSpan Deadline = TimeSpan.FromSeconds(10);
    private static TaskCompletionSource<bool> Signal() => new(TaskCreationOptions.RunContinuationsAsynchronously);
    private static AsyncVideoEnumerator<ProbeFrame> Start(ProbeSource source, AsyncVideoOptions? options = null,
        CancellationToken token = default) =>
        (AsyncVideoEnumerator<ProbeFrame>)new AsyncVideoPrototype<ProbeFrame>(source.Open, options).GetAsyncEnumerator(token);

    [Fact]
    public async Task Block_preserves_frame_order_and_consumer_ownership()
    {
        var source = new ProbeSource(12);
        var reader = Start(source, new AsyncVideoOptions(2));
        var owned = new List<ProbeFrame>();
        while (await reader.MoveNextAsync()) owned.Add(reader.Current);
        Assert.Equal(Enumerable.Range(0, 12), owned.Select(f => f.Index));
        Assert.All(owned, frame => Assert.Equal(0, frame.DisposeCalls));
        Assert.Equal(AsyncVideoEndReason.Eof, reader.EndReason);
        await reader.DisposeAsync();
        Assert.All(owned, frame => { Assert.Equal(0, frame.DisposeCalls); frame.Dispose(); });
        AssertReleased(source);
        Assert.Equal(12, reader.Yielded);
        Assert.Equal(0, reader.Dropped + reader.Discarded);
    }

    [Theory]
    [InlineData(1, 4, 5)]
    [InlineData(2, 0, 1)]
    public async Task Drop_policy_disposes_only_unclaimed_frames(int policy, int first, int second)
    {
        var source = new ProbeSource(6);
        var reader = Start(source, new AsyncVideoOptions(2, (AsyncVideoQueuePolicy)policy));
        await reader.ProducerCompletion.WaitAsync(Deadline);
        Assert.Equal(4, source.Frames.Count(f => f.DisposeCalls == 1));
        var ids = new List<int>();
        while (await reader.MoveNextAsync())
        {
            var frame = reader.Current;
            Assert.Equal(0, frame.DisposeCalls);
            ids.Add(frame.Index); frame.Dispose();
        }
        await reader.DisposeAsync();
        Assert.Equal(new[] { first, second }, ids);
        Assert.Equal(4, reader.Dropped);
        Assert.Equal(6, reader.Produced);
        AssertReleased(source);
    }

    [Fact]
    public async Task DropOldest_full_decision_cannot_race_a_consumer_claim()
    {
        using var begin = new ManualResetEventSlim();
        var source = new ProbeSource(3);
        source.ReadOverride = (index, _) =>
        {
            begin.Wait();
            return index < 3 ? AsyncVideoRead<ProbeFrame>.Success(source.NewFrame(index)) :
                AsyncVideoRead<ProbeFrame>.End(AsyncVideoEndReason.Eof);
        };
        var reader = Start(source, new AsyncVideoOptions(2, AsyncVideoQueuePolicy.DropOldest));
        // Pause exactly after a full TryWrite, before the producer decides which frame
        // to drop. This substitutes only the channel, leaving the real pump unchanged.
        var field = typeof(AsyncVideoEnumerator<ProbeFrame>).GetField("frames", BindingFlags.Instance | BindingFlags.NonPublic)!;
        var gate = typeof(AsyncVideoEnumerator<ProbeFrame>).GetField("gate", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(reader)!;
        using var channel = new PausingChannel((Channel<ProbeFrame>)field.GetValue(reader)!);
        field.SetValue(reader, channel);
        var ids = new List<int>();
        Task<bool>? claim = null;
        try
        {
            begin.Set();
            await channel.FullWrite.Task.WaitAsync(Deadline);
            // No timing assumption: if the producer did not serialize the decision,
            // a consumer can claim frame0 while it is paused. Correct code holds gate.
            if (Monitor.TryEnter(gate))
            {
                try { claim = reader.MoveNextAsync().AsTask(); }
                finally { Monitor.Exit(gate); }
            }
            channel.Resume.Set();
            if (claim != null && await claim.WaitAsync(Deadline))
            { ids.Add(reader.Current.Index); reader.Current.Dispose(); }
            while (await reader.MoveNextAsync())
            { ids.Add(reader.Current.Index); reader.Current.Dispose(); }
        }
        finally { begin.Set(); channel.Resume.Set(); await reader.DisposeAsync(); }
        AssertReleased(source);
        Assert.Equal(new[] { 1, 2 }, ids);
        Assert.Equal(1, reader.Dropped);
        Assert.Equal(0, channel.ReaderClaimsWhileWriterPaused);
        Assert.Equal(3, reader.Produced);
    }

    [Fact]
    public async Task DropOldest_releases_dropped_frame_outside_the_consumer_lock()
    {
        using var release = new ManualResetEventSlim();
        var dropping = Signal();
        var source = new ProbeSource(0);
        source.ReadOverride = (index, _) => index < 3
            ? AsyncVideoRead<ProbeFrame>.Success(source.NewFrame(index,
                index == 0 ? () => { dropping.TrySetResult(true); release.Wait(); } : null))
            : AsyncVideoRead<ProbeFrame>.End(AsyncVideoEndReason.Eof);
        var reader = Start(source, new AsyncVideoOptions(2, AsyncVideoQueuePolicy.DropOldest,
            shutdownTimeout: TimeSpan.FromMilliseconds(40)));
        try
        {
            await dropping.Task.WaitAsync(Deadline);
            // The old owner is still in Dispose; the independently queued frame1
            // must remain consumable, and shutdown must retain its own deadline.
            Assert.True(await Task.Run(() => reader.MoveNextAsync().AsTask()).WaitAsync(Deadline));
            Assert.Equal(1, reader.Current.Index); reader.Current.Dispose();
            await Assert.ThrowsAsync<TimeoutException>(() => reader.DisposeAsync().AsTask().WaitAsync(Deadline));
            Assert.True(reader.IsShutdownPending);
            Assert.Equal(0, source.DisposeCalls);
        }
        finally { release.Set(); await reader.ProducerCompletion.WaitAsync(Deadline); }
        await Until(() => !reader.IsShutdownPending);
        AssertReleased(source);
        Assert.Equal(1, reader.Yielded);
        Assert.Equal(1, reader.Dropped);
        Assert.Equal(1, reader.Discarded);
    }

    [Fact]
    public async Task Full_blocking_queue_is_bounded_and_cancel_reclaims_inflight_frame()
    {
        var third = Signal();
        var source = new ProbeSource(100);
        source.ReadOverride = (index, _) =>
        {
            var frame = source.NewFrame(index);
            if (index == 2) third.TrySetResult(true);
            return AsyncVideoRead<ProbeFrame>.Success(frame);
        };
        var reader = Start(source, new AsyncVideoOptions(2));
        await third.Task.WaitAsync(Deadline);
        // Two queued frames plus the producer's one pending write; no reader claims a frame.
        Assert.Equal(3, source.Frames.Count);
        Assert.False(reader.ProducerCompletion.IsCompleted);
        await reader.DisposeAsync();
        Assert.Equal(3, reader.Produced);
        Assert.Equal(3, reader.Discarded);
        AssertReleased(source);
    }

    [Fact]
    public async Task Early_consumer_stop_does_not_dispose_a_yielded_frame()
    {
        var source = new ProbeSource(100);
        var reader = Start(source, new AsyncVideoOptions(2));
        Assert.True(await reader.MoveNextAsync());
        var handedOff = reader.Current;
        await reader.DisposeAsync();
        Assert.Equal(0, handedOff.DisposeCalls);
        Assert.All(source.Frames.Where(f => !ReferenceEquals(f, handedOff)), f => Assert.Equal(1, f.DisposeCalls));
        handedOff.Dispose();
        AssertReleased(source);
        Assert.Equal(reader.Produced, reader.Yielded + reader.Dropped + reader.Discarded);
    }

    [Theory]
    [InlineData(1)]
    [InlineData(2)]
    public async Task Explicit_EOF_and_false_read_are_distinct(int reason)
    {
        var source = new ProbeSource(0, (AsyncVideoEndReason)reason);
        var reader = Start(source);
        Assert.False(await reader.MoveNextAsync());
        Assert.Equal((AsyncVideoEndReason)reason, reader.EndReason);
        await reader.DisposeAsync();
        AssertReleased(source);
    }

    [Theory]
    [InlineData(4)]
    [InlineData(5)]
    [InlineData(6)]
    [InlineData(7)]
    public async Task Source_failure_discards_queue_and_preserves_original_exception(int reason)
    {
        Exception error = reason == (int)AsyncVideoEndReason.Timeout ? new TimeoutException("controlled timeout") :
            new AsyncVideoSourceException((AsyncVideoEndReason)reason, "controlled backend failure");
        var source = new ProbeSource(0);
        source.ReadOverride = (index, _) => index < 2
            ? AsyncVideoRead<ProbeFrame>.Success(source.NewFrame(index)) : throw error;
        var reader = Start(source, new AsyncVideoOptions(4));
        await reader.ProducerCompletion.WaitAsync(Deadline);
        var observed = await Record.ExceptionAsync(() => reader.MoveNextAsync().AsTask());
        Assert.Same(error, observed);
        Assert.Equal((AsyncVideoEndReason)reason, reader.EndReason);
        await reader.DisposeAsync();
        Assert.Equal(0, reader.Yielded);
        AssertReleased(source);
    }

    [Fact]
    public async Task Factory_error_is_observed_without_a_source_to_release()
    {
        var error = new InvalidOperationException("controlled open failure");
        var enumerable = new AsyncVideoPrototype<ProbeFrame>(() => throw error);
        var reader = (AsyncVideoEnumerator<ProbeFrame>)enumerable.GetAsyncEnumerator();
        Assert.Same(error, await Record.ExceptionAsync(() => reader.MoveNextAsync().AsTask()));
        Assert.Equal(AsyncVideoEndReason.BackendError, reader.EndReason);
        await reader.DisposeAsync();
    }

    [Fact]
    public async Task Cancellation_before_start_never_opens_the_backend()
    {
        using var cancel = new CancellationTokenSource(); cancel.Cancel();
        var source = new ProbeSource(1);
        var reader = Start(source, token: cancel.Token);
        var error = await Assert.ThrowsAnyAsync<OperationCanceledException>(() => reader.MoveNextAsync().AsTask());
        Assert.Equal(cancel.Token, error.CancellationToken);
        await reader.DisposeAsync();
        Assert.Equal(0, source.OpenCalls);
        Assert.Equal(0, source.DisposeCalls);
        Assert.Equal(AsyncVideoEndReason.Cancelled, reader.EndReason);
    }

    [Fact]
    public async Task Cancellable_read_wakes_consumer_and_releases_source_on_producer()
    {
        using var cancel = new CancellationTokenSource();
        var entered = Signal();
        var source = new ProbeSource(0);
        source.ReadOverride = (_, token) =>
        {
            entered.TrySetResult(true);
            token.WaitHandle.WaitOne(); token.ThrowIfCancellationRequested();
            return AsyncVideoRead<ProbeFrame>.End(AsyncVideoEndReason.Eof);
        };
        var reader = Start(source, token: cancel.Token);
        Task<bool> read = reader.MoveNextAsync().AsTask();
        await entered.Task.WaitAsync(Deadline); cancel.Cancel();
        var error = await Assert.ThrowsAnyAsync<OperationCanceledException>(() => read.WaitAsync(Deadline));
        Assert.Equal(cancel.Token, error.CancellationToken);
        await reader.DisposeAsync();
        AssertReleased(source);
    }

    [Fact]
    public async Task Blocked_read_shutdown_deadline_retains_backend_until_read_returns()
    {
        using var release = new ManualResetEventSlim();
        var entered = Signal();
        var source = new ProbeSource(0);
        source.ReadOverride = (index, _) =>
        {
            entered.TrySetResult(true); release.Wait();
            return AsyncVideoRead<ProbeFrame>.Success(source.NewFrame(index));
        };
        var reader = Start(source, new AsyncVideoOptions(shutdownTimeout: TimeSpan.FromMilliseconds(40)));
        Task<bool> read = reader.MoveNextAsync().AsTask();
        try
        {
            await entered.Task.WaitAsync(Deadline);
            await Assert.ThrowsAsync<TimeoutException>(() => reader.DisposeAsync().AsTask().WaitAsync(Deadline));
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => read.WaitAsync(Deadline));
            Assert.Equal(0, source.DisposeCalls);
            Assert.True(reader.IsShutdownPending);
        }
        finally { release.Set(); await reader.ProducerCompletion.WaitAsync(Deadline); }
        await Until(() => !reader.IsShutdownPending);
        AssertReleased(source);
    }

    [Fact]
    public async Task Blocking_backend_cancellation_callback_cannot_delay_consumer_deadline_or_race_release()
    {
        using var cancel = new CancellationTokenSource();
        using var release = new ManualResetEventSlim();
        var reading = Signal(); var inCallback = Signal();
        var source = new ProbeSource(0);
        CancellationTokenRegistration registration = default;
        source.ReadOverride = (_, token) =>
        {
            registration = token.Register(() => { inCallback.TrySetResult(true); release.Wait(); });
            reading.TrySetResult(true); token.WaitHandle.WaitOne();
            return AsyncVideoRead<ProbeFrame>.End(AsyncVideoEndReason.NoFrame);
        };
        var reader = Start(source, new AsyncVideoOptions(shutdownTimeout: TimeSpan.FromMilliseconds(40)), cancel.Token);
        try
        {
            await reading.Task.WaitAsync(Deadline); cancel.Cancel();
            await inCallback.Task.WaitAsync(Deadline);
            await Assert.ThrowsAsync<TimeoutException>(() => reader.DisposeAsync().AsTask().WaitAsync(Deadline));
            Assert.True(reader.IsShutdownPending);
            Assert.Equal(0, source.DisposeCalls);
        }
        finally { release.Set(); await reader.ProducerCompletion.WaitAsync(Deadline); registration.Dispose(); }
        await Until(() => !reader.IsShutdownPending);
        AssertReleased(source);
    }

    [Fact]
    public async Task Blocking_frame_cleanup_has_a_deadline_and_retains_queued_owners()
    {
        using var release = new ManualResetEventSlim();
        var cleaning = Signal();
        var source = new ProbeSource(0);
        source.ReadOverride = (index, _) => index < 2
            ? AsyncVideoRead<ProbeFrame>.Success(source.NewFrame(index,
                index == 0 ? () => { cleaning.TrySetResult(true); release.Wait(); } : null))
            : AsyncVideoRead<ProbeFrame>.End(AsyncVideoEndReason.Eof);
        var reader = Start(source, new AsyncVideoOptions(2, shutdownTimeout: TimeSpan.FromMilliseconds(40)));
        await reader.ProducerCompletion.WaitAsync(Deadline);
        Task disposal = reader.DisposeAsync().AsTask();
        try
        {
            await cleaning.Task.WaitAsync(Deadline);
            await Assert.ThrowsAsync<TimeoutException>(() => disposal.WaitAsync(Deadline));
            Assert.True(reader.IsShutdownPending);
        }
        finally { release.Set(); }
        await Until(() => !reader.IsShutdownPending);
        AssertReleased(source);
    }

    [Fact]
    public async Task Cleanup_error_attempts_every_frame_and_does_not_replace_source_error()
    {
        var primary = new AsyncVideoSourceException(AsyncVideoEndReason.DecodeError, "controlled decode failure");
        var source = new ProbeSource(0) { OnRelease = () => throw new InvalidOperationException("controlled release failure") };
        source.ReadOverride = (index, _) => index < 3
            ? AsyncVideoRead<ProbeFrame>.Success(source.NewFrame(index, () => throw new InvalidOperationException("controlled frame release failure")))
            : throw primary;
        var reader = Start(source, new AsyncVideoOptions(4));
        await reader.ProducerCompletion.WaitAsync(Deadline);
        Assert.Same(primary, await Record.ExceptionAsync(() => reader.MoveNextAsync().AsTask()));
        await reader.DisposeAsync();
        AssertReleased(source);
    }

    [Fact]
    public async Task Dispose_exposes_a_source_error_not_previously_observed_by_the_consumer()
    {
        var error = new InvalidOperationException("controlled unobserved source error");
        var source = new ProbeSource(0) { ReadOverride = (_, _) => throw error };
        var reader = Start(source);
        await reader.ProducerCompletion.WaitAsync(Deadline);
        Assert.Same(error, await Record.ExceptionAsync(() => reader.DisposeAsync().AsTask()));
        AssertReleased(source);
    }

    [Fact]
    public async Task Dispose_exposes_cleanup_error_after_attempting_every_queued_frame()
    {
        var error = new InvalidOperationException("controlled queued frame cleanup failure");
        var source = new ProbeSource(0);
        source.ReadOverride = (index, _) => index < 3
            ? AsyncVideoRead<ProbeFrame>.Success(source.NewFrame(index, () => throw error))
            : AsyncVideoRead<ProbeFrame>.End(AsyncVideoEndReason.Eof);
        var reader = Start(source, new AsyncVideoOptions(3));
        await reader.ProducerCompletion.WaitAsync(Deadline);
        Assert.Same(error, await Record.ExceptionAsync(() => reader.DisposeAsync().AsTask()));
        Assert.Equal(AsyncVideoEndReason.BackendError, reader.EndReason);
        AssertReleased(source);
    }

    [Fact]
    public async Task Invalid_source_result_is_an_error_and_still_releases_the_source()
    {
        var source = new ProbeSource(0) { ReadOverride = (_, _) => default };
        var reader = Start(source);
        await Assert.ThrowsAsync<InvalidOperationException>(() => reader.MoveNextAsync().AsTask());
        Assert.Equal(AsyncVideoEndReason.BackendError, reader.EndReason);
        await reader.DisposeAsync();
        AssertReleased(source);
    }

    [Fact]
    public async Task Concurrent_move_next_and_second_enumerator_are_rejected()
    {
        var entered = Signal();
        var source = new ProbeSource(0);
        source.ReadOverride = (_, token) => { entered.TrySetResult(true); token.WaitHandle.WaitOne(); token.ThrowIfCancellationRequested(); return default; };
        var enumerable = new AsyncVideoPrototype<ProbeFrame>(source.Open);
        var reader = (AsyncVideoEnumerator<ProbeFrame>)enumerable.GetAsyncEnumerator();
        Assert.Throws<InvalidOperationException>(() => enumerable.GetAsyncEnumerator());
        Task<bool> first = reader.MoveNextAsync().AsTask();
        await entered.Task.WaitAsync(Deadline);
        await Assert.ThrowsAsync<InvalidOperationException>(() => reader.MoveNextAsync().AsTask());
        Task one = reader.DisposeAsync().AsTask(); Task two = reader.DisposeAsync().AsTask();
        Assert.Same(one, two); await one;
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => first);
        await Assert.ThrowsAsync<ObjectDisposedException>(() => reader.MoveNextAsync().AsTask());
        AssertReleased(source);
    }

    [Fact]
    public async Task External_cancellation_racing_disposal_keeps_one_source_and_releases_every_owner()
    {
        for (int iteration = 0; iteration < 64; ++iteration)
        {
            using var cancel = new CancellationTokenSource();
            var entered = Signal();
            var source = new ProbeSource(0);
            source.ReadOverride = (index, _) =>
            {
                entered.TrySetResult(true);
                return AsyncVideoRead<ProbeFrame>.Success(source.NewFrame(index));
            };
            var reader = Start(source, new AsyncVideoOptions(2), cancel.Token);
            await entered.Task.WaitAsync(Deadline);
            await Task.WhenAll(Task.Run(() => cancel.Cancel()), Task.Run(async () => await reader.DisposeAsync())).WaitAsync(Deadline);
            AssertReleased(source);
            Assert.False(reader.IsShutdownPending);
            Assert.Equal(reader.Produced, reader.Discarded);
        }
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(2)]
    public async Task Ownership_stress_repeated_full_and_early_consumption(int policy)
    {
        for (int iteration = 0; iteration < 64; ++iteration)
        {
            var source = new ProbeSource(32);
            var reader = Start(source, new AsyncVideoOptions(2, (AsyncVideoQueuePolicy)policy));
            try
            {
                while (await reader.MoveNextAsync())
                {
                    Assert.Equal(0, reader.Current.DisposeCalls);
                    reader.Current.Dispose();
                    if ((iteration & 1) == 0) break;
                }
            }
            finally { await reader.DisposeAsync(); }
            AssertReleased(source);
            Assert.Equal(reader.Produced, reader.Yielded + reader.Dropped + reader.Discarded);
        }
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    [InlineData(4097)]
    public void Capacity_is_explicitly_bounded(int capacity) => Assert.Throws<ArgumentOutOfRangeException>(() => new AsyncVideoOptions(capacity));

    [Fact]
    public void Invalid_policy_deadline_and_source_are_rejected()
    {
        Assert.Throws<ArgumentOutOfRangeException>(() => new AsyncVideoOptions(policy: (AsyncVideoQueuePolicy)3));
        Assert.Throws<ArgumentOutOfRangeException>(() => new AsyncVideoOptions(shutdownTimeout: TimeSpan.Zero));
        Assert.Throws<ArgumentOutOfRangeException>(() => new AsyncVideoOptions(shutdownTimeout: TimeSpan.FromMinutes(2)));
        Assert.Throws<ArgumentNullException>(() => new AsyncVideoPrototype<ProbeFrame>(null!));
        Assert.Throws<ArgumentOutOfRangeException>(() => AsyncVideoRead<ProbeFrame>.End(AsyncVideoEndReason.None));
        Assert.Throws<ArgumentNullException>(() => AsyncVideoRead<ProbeFrame>.Success(null!));
        Assert.Throws<ArgumentNullException>(() => AsyncFileVideoPrototype.Open(null!));
    }

    private static async Task Until(Func<bool> predicate)
    {
        using var deadline = new CancellationTokenSource(Deadline);
        while (!predicate()) await Task.Delay(1, deadline.Token);
    }
    private static void AssertReleased(ProbeSource source)
    {
        Assert.Equal(1, source.OpenCalls);
        Assert.Equal(1, source.DisposeCalls);
        Assert.Equal(source.FactoryThread, source.ReleaseThread);
        Assert.All(source.ReadThreads, thread => Assert.Equal(source.FactoryThread, thread));
        Assert.All(source.Frames, frame => Assert.Equal(1, frame.DisposeCalls));
    }
    private sealed class ProbeFrame : IDisposable
    {
        private readonly Action? onDispose;
        private int disposed;
        internal ProbeFrame(int index, Action? onDispose) { Index = index; this.onDispose = onDispose; }
        internal int Index { get; }
        internal int DisposeCalls => Volatile.Read(ref disposed);
        public void Dispose() { Interlocked.Increment(ref disposed); onDispose?.Invoke(); }
    }
    private sealed class PausingChannel : Channel<ProbeFrame>, IDisposable
    {
        internal readonly TaskCompletionSource<bool> FullWrite = Signal();
        internal readonly ManualResetEventSlim Resume = new();
        private int paused, injected, readerClaims;
        internal int ReaderClaimsWhileWriterPaused => Volatile.Read(ref readerClaims);
        internal PausingChannel(Channel<ProbeFrame> channel)
        { Reader = new ObservedReader(this, channel.Reader); Writer = new PausedWriter(this, channel.Writer); }
        public void Dispose() => Resume.Dispose();
        private sealed class PausedWriter(PausingChannel owner, ChannelWriter<ProbeFrame> writer) : ChannelWriter<ProbeFrame>
        {
            public override bool TryWrite(ProbeFrame item)
            {
                bool written = writer.TryWrite(item);
                if (!written && Interlocked.Exchange(ref owner.injected, 1) == 0)
                {
                    Volatile.Write(ref owner.paused, 1); owner.FullWrite.TrySetResult(true);
                    if (!owner.Resume.Wait(Deadline)) throw new TimeoutException("Controlled full-write pause was not released.");
                    Volatile.Write(ref owner.paused, 0);
                }
                return written;
            }
            public override bool TryComplete(Exception? error = null) => writer.TryComplete(error);
            public override ValueTask<bool> WaitToWriteAsync(CancellationToken cancellationToken = default) => writer.WaitToWriteAsync(cancellationToken);
        }
        private sealed class ObservedReader(PausingChannel owner, ChannelReader<ProbeFrame> reader) : ChannelReader<ProbeFrame>
        {
            public override Task Completion => reader.Completion;
            public override bool TryRead(out ProbeFrame item)
            {
                if (Volatile.Read(ref owner.paused) != 0) Interlocked.Increment(ref owner.readerClaims);
                return reader.TryRead(out item!);
            }
            public override ValueTask<bool> WaitToReadAsync(CancellationToken cancellationToken = default) => reader.WaitToReadAsync(cancellationToken);
        }
    }
    private sealed class ProbeSource : IAsyncVideoSource<ProbeFrame>
    {
        private readonly int count;
        private readonly AsyncVideoEndReason end;
        private int reads, opens, disposals;
        internal ProbeSource(int count, AsyncVideoEndReason end = AsyncVideoEndReason.Eof) { this.count = count; this.end = end; }
        internal readonly ConcurrentQueue<ProbeFrame> Frames = new();
        internal readonly ConcurrentQueue<int> ReadThreads = new();
        internal Func<int, CancellationToken, AsyncVideoRead<ProbeFrame>>? ReadOverride;
        internal Action? OnRelease;
        internal int FactoryThread, ReleaseThread;
        internal int OpenCalls => Volatile.Read(ref opens);
        internal int DisposeCalls => Volatile.Read(ref disposals);
        internal IAsyncVideoSource<ProbeFrame> Open() { FactoryThread = Environment.CurrentManagedThreadId; Interlocked.Increment(ref opens); return this; }
        internal ProbeFrame NewFrame(int index, Action? onDispose = null) { var frame = new ProbeFrame(index, onDispose); Frames.Enqueue(frame); return frame; }
        public AsyncVideoRead<ProbeFrame> Read(CancellationToken token)
        {
            ReadThreads.Enqueue(Environment.CurrentManagedThreadId);
            int index = Interlocked.Increment(ref reads) - 1;
            return ReadOverride != null ? ReadOverride(index, token) : index < count
                ? AsyncVideoRead<ProbeFrame>.Success(NewFrame(index)) : AsyncVideoRead<ProbeFrame>.End(end);
        }
        public void Dispose() { ReleaseThread = Environment.CurrentManagedThreadId; Interlocked.Increment(ref disposals); OnRelease?.Invoke(); }
    }
}
