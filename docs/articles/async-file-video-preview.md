# Async File Video Preview / 文件异步帧读取预览

`VideoFileFrameReader` is a public **preview** for an existing local Motion JPEG AVI file, using the fixed OpenCV 5.1.0 CV_MJPEG backend. It is available on netcoreapp3.1 and .NET 5–10 with the Full and Mini packages. The eight .NET Framework targets exclude these six new types. This preview adds 6 public types and 34 members without removing existing APIs; native ABI remains 1.

这是可供普通应用调用的公开预览。Windows x64 已实测七个现代 TFM；[Linux 补充测量](async-file-linux-preview.md)在 Ubuntu 22.04.5 x64 上实测 Full/Mini 的 .NET 8/10 原生消费。原 Linux 纯托管队列、所有权与关闭测试保留。其他 Linux TFM/发行版、摄像头、网络流、任意后端、通用 EOF 判定、原生读取可中断性及稳定 API 晋升仍需单独验收。

## Read a file

Reference `JYPPX.OpenCV.CSharp.API` and one matching Full or Mini native runtime package. Use the separately delivered preview managed archive: earlier 5.1.0 archives do not contain this API. Restore from an isolated feed/cache when comparing archives with the same package version.

```csharp
using JYPPX.OpenCvSharp.VideoIO;

await using var reader = VideoFileFrameReader.Open(
    "sample-mjpeg.avi",
    new VideoFrameReaderOptions(capacity: 4,
        queuePolicy: VideoFrameQueuePolicy.Block));

await foreach (VideoFrame frame in reader.WithCancellation(cancellationToken))
{
    using (frame)
    {
        // Use frame.Image here. Keep the frame alive for all image access.
        Console.WriteLine($"{frame.Index}: {frame.Image.Cols}x{frame.Image.Rows}");
    }
}
```

Opening validates a local path; the dedicated producer opens the private capture lazily when enumeration starts. A reader supports exactly one enumeration and one outstanding `MoveNextAsync`. Dispose each delivered frame, including after early exit. A delivered frame owns its independent `Mat`, remains valid after later reads and capture disposal, and is never reused by the producer. Retaining frames also retains their image memory.

## Bounded queue and timestamps

| Policy | Full queue behavior |
| --- | --- |
| `Block` (default) | Wait for capacity, preserving every decoded frame in file order. |
| `DropOldest` | Claim the oldest unclaimed frame atomically, release it outside the claim lock, and accept the replacement. |
| `DropNewest` | Release the incoming frame and keep the queued frames. |

Capacity is 1–4096, defaults to 4, and bounds queued frames. The producer can additionally own one pending frame. Decoder buffers and consumer-retained frames have separate lifetimes; capacity does not bound native allocation. `ProducedFrames`, `YieldedFrames`, `DroppedFrames`, and `DiscardedFrames` describe those transfers. Accounting settles after shutdown finishes.

`Index` is the zero-based decoded source index, so drop policies can leave gaps. `PositionMilliseconds` is a finite, nonnegative backend position when available, not a guaranteed presentation timestamp. `DecodedTimestamp` uses the monotonic `Stopwatch` clock and its frequency, not UTC.

## EOF, errors and shutdown

The fixed CV_MJPEG backend reports the length of its parsed frame index. The adapter accepts only an exactly representable nonnegative integer count; successful opening also requires at least one indexed frame. It reports `Eof` only after decoding that many frames. A false read or empty frame before that boundary is `DecodeError`. This rule does not apply to arbitrary files/backends or prove that bytes outside the parsed index were valid. Keep the input unchanged for the reader lifetime. The retained file handle denies Windows writes/deletion; `FileShare.Read` is not a cross-platform immutability or filesystem snapshot guarantee.

Source failures propagate through `MoveNextAsync`; `Error` retains the original exception. `VideoFrameReadException.EndReason` classifies indexed decode/count failures. Opening/read/release exceptions use `BackendError`; missing paths can fail synchronously in `Open`. `NoFrame`, `Timeout`, and `BackendDisconnected` remain representable states for future backend work, without claiming this file backend diagnoses all such conditions.

Cancellation stops managed delivery, preserves the enumeration cancellation token, and releases unclaimed frames. Native `Read` is synchronous. The default two-second shutdown deadline (configurable above zero through one minute) can produce `TimeoutException` while the in-flight read or cleanup still owns its resources. It cannot promise native interruption or a hard real-time bound. Reader and enumerator disposal share one task and outcome; already delivered frames still belong to the consumer.

如果关闭超时，保留 reader，检查 `IsShutdownPending`，并在应用可接受的期限内调用 `WaitForShutdownAsync(waitCancellationToken)` 等待最终清理。调用该方法前必须已开始 `DisposeAsync`。取消这个等待只停止等待，不释放仍被原生操作使用的 owner。重复 `DisposeAsync` 仍返回原结果；后续清理完成不把原超时改成成功。清理完成后可检查 `Error`，它也会记录晚到的后端异常。

## Evidence and remaining work

The [public preview receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/video/async-public-5.1.0-evidence.json) retains the actual package, source/API snapshot, candidate SPDX, TRX and consumer logs. Windows/Linux .NET 8/10 each pass 57 package cases (25 public/count and 32 queue cases), with no skips. Fourteen normal application consumers, Full/Mini across all seven exact installed CLR versions with roll-forward disabled, validate 2,184 primary frame pixels and 448 complete/early-stop sessions. Each also rejects a corrupted second indexed JPEG as `DecodeError` and verifies a pre-cancelled token. A possible valid first frame in the corruption case is recorded separately from the primary frame count.

```powershell
pwsh -NoProfile -File scripts/Test-AsyncPublic51Evidence.ps1
```

The original Windows native runtime archives retain source `2b3942a` / hosted run 48233730659 and their original bytes. The Linux supplement uses the original `5.1.0-libpng.8488544` local candidate archives with their separately recorded build inputs. No native rebuild or NuGet/tag/Release publication is implied. Historical internal/queue receipts and existing product deliveries retain their own identities. The [original owner ADR](async-video-owner-adr.md) continues to define the broader backend/stable promotion work; this preview is its bounded file supplement.
