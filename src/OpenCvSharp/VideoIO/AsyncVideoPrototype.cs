#if NETCOREAPP3_1_OR_GREATER
using System;
using System.Collections.Generic;
using System.Runtime.ExceptionServices;
using System.Threading;
using System.Threading.Channels;
using System.Threading.Tasks;

namespace JYPPX.OpenCvSharp.VideoIO
{
    // Internal prototype: the synchronous capture API remains the public contract.
    internal enum AsyncVideoQueuePolicy { Block, DropOldest, DropNewest }
    internal enum AsyncVideoEndReason { None, Eof, NoFrame, Cancelled, Timeout, BackendDisconnected, DecodeError, BackendError }

    internal sealed class AsyncVideoOptions
    {
        internal AsyncVideoOptions(int capacity = 4, AsyncVideoQueuePolicy policy = AsyncVideoQueuePolicy.Block,
            TimeSpan? shutdownTimeout = null)
        {
            if (capacity < 1 || capacity > 4096) throw new ArgumentOutOfRangeException(nameof(capacity));
            if (policy < AsyncVideoQueuePolicy.Block || policy > AsyncVideoQueuePolicy.DropNewest)
                throw new ArgumentOutOfRangeException(nameof(policy));
            TimeSpan timeout = shutdownTimeout ?? TimeSpan.FromSeconds(2);
            if (timeout <= TimeSpan.Zero || timeout > TimeSpan.FromMinutes(1))
                throw new ArgumentOutOfRangeException(nameof(shutdownTimeout));
            Capacity = capacity; Policy = policy; ShutdownTimeout = timeout;
        }
        internal int Capacity { get; }
        internal AsyncVideoQueuePolicy Policy { get; }
        internal TimeSpan ShutdownTimeout { get; }
    }

    internal readonly struct AsyncVideoRead<T> where T : class, IDisposable
    {
        private AsyncVideoRead(T? frame, AsyncVideoEndReason reason) { Frame = frame; EndReason = reason; }
        internal T? Frame { get; }
        internal AsyncVideoEndReason EndReason { get; }
        internal static AsyncVideoRead<T> Success(T frame) =>
            new AsyncVideoRead<T>(frame ?? throw new ArgumentNullException(nameof(frame)), AsyncVideoEndReason.None);
        internal static AsyncVideoRead<T> End(AsyncVideoEndReason reason)
        {
            if (reason != AsyncVideoEndReason.Eof && reason != AsyncVideoEndReason.NoFrame)
                throw new ArgumentOutOfRangeException(nameof(reason));
            return new AsyncVideoRead<T>(null, reason);
        }
    }

    internal interface IAsyncVideoSource<T> : IDisposable where T : class, IDisposable
    {
        AsyncVideoRead<T> Read(CancellationToken cancellationToken);
    }

    internal sealed class AsyncVideoSourceException : Exception
    {
        internal AsyncVideoSourceException(AsyncVideoEndReason reason, string message) : base(message)
        {
            if (reason != AsyncVideoEndReason.DecodeError && reason != AsyncVideoEndReason.BackendDisconnected &&
                reason != AsyncVideoEndReason.BackendError) throw new ArgumentOutOfRangeException(nameof(reason));
            Reason = reason;
        }
        internal AsyncVideoEndReason Reason { get; }
    }

    internal sealed class AsyncVideoPrototype<T> : IAsyncEnumerable<T> where T : class, IDisposable
    {
        private readonly Func<IAsyncVideoSource<T>> factory;
        private readonly AsyncVideoOptions options;
        private int started;
        internal AsyncVideoPrototype(Func<IAsyncVideoSource<T>> factory, AsyncVideoOptions? options = null)
        {
            this.factory = factory ?? throw new ArgumentNullException(nameof(factory));
            this.options = options ?? new AsyncVideoOptions();
        }
        public IAsyncEnumerator<T> GetAsyncEnumerator(CancellationToken cancellationToken = default)
        {
            if (Interlocked.Exchange(ref started, 1) != 0)
                throw new InvalidOperationException("An async video reader has one producer and one consumer.");
            return new AsyncVideoEnumerator<T>(factory, options, cancellationToken);
        }
    }

    internal sealed class AsyncVideoEnumerator<T> : IAsyncEnumerator<T> where T : class, IDisposable
    {
        private readonly Channel<T> frames;
        private readonly CancellationTokenSource stop;
        private readonly CancellationToken stopToken;
        private readonly CancellationToken externalToken;
        private readonly CancellationTokenRegistration externalCancellation;
        private readonly CancellationTokenSource backendStop = new CancellationTokenSource();
        private readonly TaskCompletionSource<Task> stopActions = new TaskCompletionSource<Task>(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly AsyncVideoOptions options;
        private readonly object gate = new object();
        private readonly object sourceLifecycleGate = new object();
        private readonly object stopLifecycleGate = new object();
        private readonly Task producer;
        private ExceptionDispatchInfo? failure;
        private ExceptionDispatchInfo? cleanupFailure;
        private ExceptionDispatchInfo? observedFailure;
        private Task? disposal;
        private Task? shutdown;
        private readonly TaskCompletionSource<Task> shutdownStarted = new TaskCompletionSource<Task>(TaskCreationOptions.RunContinuationsAsynchronously);
        private T? current;
        private int moving;
        private int disposed;
        private int endReason;
        private bool sourceReleased;
        private bool tokensDisposed;
        private AsyncVideoEndReason sourceEndReason;
        private long produced, yielded, dropped, discarded;

        internal AsyncVideoEnumerator(Func<IAsyncVideoSource<T>> factory, AsyncVideoOptions options, CancellationToken token)
        {
            this.options = options;
            externalToken = token;
            frames = Channel.CreateBounded<T>(new BoundedChannelOptions(options.Capacity)
            { FullMode = BoundedChannelFullMode.Wait, SingleWriter = true, SingleReader = false,
              AllowSynchronousContinuations = false });
            stop = new CancellationTokenSource();
            stopToken = stop.Token;
            // Even a backend ignoring cancellation cannot retain queued, unclaimed frames.
            stopToken.Register(BeginStopActions);
            externalCancellation = token.Register(RequestStop);
            producer = Task.Factory.StartNew(() => Produce(factory), CancellationToken.None,
                TaskCreationOptions.LongRunning, TaskScheduler.Default);
        }

        public T Current => current ?? throw new InvalidOperationException("No current frame.");
        internal Task ProducerCompletion => producer;
        internal Task PendingShutdown => shutdownStarted.Task.Unwrap();
        internal Exception? RecordedError { get { lock (gate) return (failure ?? cleanupFailure)?.SourceException; } }
        internal AsyncVideoEndReason EndReason => (AsyncVideoEndReason)Volatile.Read(ref endReason);
        internal long Produced => Interlocked.Read(ref produced);
        internal long Yielded => Interlocked.Read(ref yielded);
        internal long Dropped => Interlocked.Read(ref dropped);
        internal long Discarded => Interlocked.Read(ref discarded);
        internal bool IsShutdownPending => stopToken.IsCancellationRequested &&
            !(Volatile.Read(ref shutdown)?.IsCompleted ??
                (producer.IsCompleted && stopActions.Task.IsCompleted && stopActions.Task.Result.IsCompleted));

        private void RecordCleanup(Exception error)
        {
            lock (gate)
            {
                if (cleanupFailure == null) cleanupFailure = ExceptionDispatchInfo.Capture(error);
                if (failure == null) Volatile.Write(ref endReason, (int)AsyncVideoEndReason.BackendError);
            }
        }
        private void DisposeFrame(T frame, bool isDrop)
        {
            try { frame.Dispose(); }
            catch (Exception error) { RecordCleanup(error); RequestStop(); }
            finally
            {
                if (isDrop) Interlocked.Increment(ref dropped);
                else Interlocked.Increment(ref discarded);
            }
        }
        private void DrainQueue()
        {
            while (true)
            {
                T? frame;
                lock (gate) { if (!frames.Reader.TryRead(out frame)) return; }
                DisposeFrame(frame, false);
            }
        }
        private void BeginStopActions()
        {
            Interlocked.CompareExchange(ref endReason, (int)AsyncVideoEndReason.Cancelled, (int)AsyncVideoEndReason.None);
            // A backend callback or a frame's Dispose can block. Neither is allowed to block
            // the consumer's cancellation notification or its shutdown deadline. Their tasks
            // retain all owners, and shutdown joins both tasks before disposing the tokens.
            Task cancelBackend = Task.Factory.StartNew(() =>
            {
                try
                {
                    // A cancellation callback may still touch its source. Serialize callbacks
                    // with release; ordinary completion must not later cancel a freed source.
                    lock (sourceLifecycleGate) { if (!sourceReleased) backendStop.Cancel(); }
                }
                catch (Exception error) { RecordCleanup(error); }
            }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
            Task drain = Task.Factory.StartNew(DrainQueue, CancellationToken.None,
                TaskCreationOptions.LongRunning, TaskScheduler.Default);
            stopActions.TrySetResult(Task.WhenAll(cancelBackend, drain));
        }
        private void RequestStop()
        {
            lock (stopLifecycleGate)
            {
                if (tokensDisposed) return;
                try { stop.Cancel(); }
                catch (Exception error) { RecordCleanup(error); }
            }
        }
        private void Fail(Exception error)
        {
            lock (gate)
            {
                if (failure == null)
                {
                    failure = ExceptionDispatchInfo.Capture(error);
                    Volatile.Write(ref endReason, (int)(error is VideoFrameReadException file ? (AsyncVideoEndReason)file.EndReason :
                        error is AsyncVideoSourceException source ? source.Reason :
                        error is TimeoutException ? AsyncVideoEndReason.Timeout : AsyncVideoEndReason.BackendError));
                }
            }
            RequestStop();
        }
        private void ThrowTerminal()
        {
            ExceptionDispatchInfo? error;
            lock (gate)
            {
                error = failure ?? cleanupFailure;
                if (error != null) observedFailure = error;
            }
            if (error != null) error.Throw();
            if (stop.IsCancellationRequested)
            {
                Volatile.Write(ref endReason, (int)AsyncVideoEndReason.Cancelled);
                externalToken.ThrowIfCancellationRequested();
                stopToken.ThrowIfCancellationRequested();
            }
        }

        private void Produce(Func<IAsyncVideoSource<T>> factory)
        {
            IAsyncVideoSource<T>? source = null;
            try
            {
                stopToken.ThrowIfCancellationRequested();
                source = factory() ?? throw new InvalidOperationException("The video source factory returned null.");
                while (true)
                {
                    stopToken.ThrowIfCancellationRequested();
                    AsyncVideoRead<T> read = source.Read(backendStop.Token);
                    if (read.Frame == null)
                    {
                        if (read.EndReason != AsyncVideoEndReason.Eof && read.EndReason != AsyncVideoEndReason.NoFrame)
                            throw new InvalidOperationException("A source must report a frame or an explicit terminal reason.");
                        sourceEndReason = read.EndReason;
                        break;
                    }
                    T owned = read.Frame;
                    Interlocked.Increment(ref produced);
                    try
                    {
                        while (true)
                        {
                            bool written;
                            T? old = null;
                            lock (gate)
                            {
                                stopToken.ThrowIfCancellationRequested();
                                written = frames.Writer.TryWrite(owned);
                                // One decision owns both the full observation and the dropped
                                // frame. A consumer or cancellation drain cannot open a slot
                                // between them and cause an unnecessary second removal.
                                if (!written && options.Policy == AsyncVideoQueuePolicy.DropOldest)
                                    frames.Reader.TryRead(out old);
                            }
                            if (written) { owned = null!; break; }
                            if (options.Policy == AsyncVideoQueuePolicy.DropNewest) { DisposeFrame(owned, true); owned = null!; break; }
                            if (options.Policy == AsyncVideoQueuePolicy.DropOldest)
                            {
                                // Release callbacks may block or reenter. The claimed frame
                                // belongs to the producer; keep disposal outside the queue lock.
                                if (old != null) DisposeFrame(old, true);
                            }
                            else if (!frames.Writer.WaitToWriteAsync(stopToken).AsTask().GetAwaiter().GetResult())
                                throw new InvalidOperationException("The frame queue closed while its producer was active.");
                        }
                    }
                    finally { if (owned != null) DisposeFrame(owned, false); }
                }
            }
            catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
            catch (Exception error) { Fail(error); }
            finally
            {
                // A native Read may still be active after a consumer's shutdown deadline. Only
                // this dedicated producer may release the source, after Read has returned.
                lock (sourceLifecycleGate)
                {
                    try { source?.Dispose(); }
                    catch (Exception error) { Fail(error); }
                    finally { sourceReleased = true; }
                }
                if (stop.IsCancellationRequested) DrainQueue();
                frames.Writer.TryComplete();
            }
        }

        public async ValueTask<bool> MoveNextAsync()
        {
            if (Volatile.Read(ref disposed) != 0) throw new ObjectDisposedException(nameof(AsyncVideoEnumerator<T>));
            if (Interlocked.Exchange(ref moving, 1) != 0) throw new InvalidOperationException("Concurrent MoveNextAsync is not supported.");
            try
            {
                current = null; // The consumer owns the previously yielded frame.
                while (true)
                {
                    ThrowTerminal();
                    T? next;
                    lock (gate)
                    {
                        // Serialize the claim against source failure publication. Queue drains
                        // and drops can only dispose a frame they successfully removed.
                        if (failure == null && !stop.IsCancellationRequested && frames.Reader.TryRead(out next))
                        {
                            current = next; Interlocked.Increment(ref yielded); return true;
                        }
                    }
                    bool available;
                    try { available = await frames.Reader.WaitToReadAsync(stopToken).ConfigureAwait(false); }
                    catch (OperationCanceledException) { ThrowTerminal(); throw; }
                    if (!available)
                    {
                        ThrowTerminal();
                        Volatile.Write(ref endReason, (int)sourceEndReason);
                        return false;
                    }
                }
            }
            finally { Volatile.Write(ref moving, 0); }
        }

        public ValueTask DisposeAsync()
        {
            TaskCompletionSource<bool>? completion = null;
            Task result;
            lock (gate)
            {
                if (disposal == null)
                {
                    Volatile.Write(ref disposed, 1);
                    completion = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
                    disposal = completion.Task;
                }
                result = disposal;
            }
            // Cancellation invokes backend and frame cleanup callbacks. Never run them under
            // the state lock, including the synchronous portion of an async method.
            if (completion != null) _ = CompleteStopAsync(completion);
            return new ValueTask(result);
        }
        private async Task CompleteStopAsync(TaskCompletionSource<bool> completion)
        {
            try { await StopAsync().ConfigureAwait(false); completion.TrySetResult(true); }
            catch (Exception error) { completion.TrySetException(error); }
        }
        private async Task StopAsync()
        {
            RequestStop();
            if (EndReason == AsyncVideoEndReason.None) Volatile.Write(ref endReason, (int)AsyncVideoEndReason.Cancelled);
            Task pending = Task.WhenAll(producer, stopActions.Task.Unwrap());
            Volatile.Write(ref shutdown, pending);
            shutdownStarted.TrySetResult(pending);
            using var deadline = new CancellationTokenSource();
            if (!pending.IsCompleted && await Task.WhenAny(pending, Task.Delay(options.ShutdownTimeout, deadline.Token)).ConfigureAwait(false) != pending)
            {
                _ = pending.ContinueWith(_ => DisposeTokens(), CancellationToken.None,
                    TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
                throw new TimeoutException("Video shutdown is pending; in-flight reads, callbacks and cleanup retain their owners until they return.");
            }
            deadline.Cancel();
            await pending.ConfigureAwait(false);
            DisposeTokens();
            ExceptionDispatchInfo? cleanup;
            lock (gate)
            {
                cleanup = failure ?? cleanupFailure;
                if (ReferenceEquals(cleanup, observedFailure)) cleanup = null;
                else if (cleanup != null) observedFailure = cleanup;
            }
            if (cleanup != null) cleanup.Throw();
        }
        private void DisposeTokens()
        {
            // Join a racing external cancellation before taking the token lifecycle lock.
            // No cancellation source is disposed while its Cancel callbacks are active.
            externalCancellation.Dispose();
            lock (stopLifecycleGate)
            {
                tokensDisposed = true;
                stop.Dispose(); backendStop.Dispose();
            }
        }
    }
}
#endif
