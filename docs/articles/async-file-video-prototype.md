# Internal Async File Video Prototype / 文件异步帧读取原型

This page describes the retained original internal measurements. For the subsequent callable surface and current API baseline, use the [public CV_MJPEG file preview](async-file-video-preview.md). Original receipts below keep their historical source/package identities.

The 5.1.0 internal prototype implements an owned file reader with a bounded queue. It is compiled for netcoreapp3.1 and .NET 5–10. The eight .NET Framework targets retain their existing surface. Applications use the synchronous `VideoCapture` API; the packaged prototype is exercised by the repository's test friend assembly.

5.1.0 已实现 internal 文件读取原型。一个专用 producer 线程创建、读取并释放私有 capture；每次成功读取创建独立的 `Mat`，交给 consumer 后由 consumer 释放。后续读取和 capture 释放不会覆盖已交付图像。每个 reader 只有一次枚举，禁止并发 `MoveNextAsync`。

| Queue policy | Full queue behavior |
| --- | --- |
| Block (default) | Wait for space; preserve file order. |
| DropOldest | Atomically claim and dispose the oldest queued frame before accepting its replacement. |
| DropNewest | Dispose the incoming frame and retain the queued frames. |

Capacity bounds queued frames. The producer may own one additional pending frame; the decoder's own buffers and frames retained by consumers have separate lifetimes. This capacity is not a native allocation limit.

取消会停止 managed 交付并释放所有未交付帧。后端取消回调与 capture 释放互斥；capture 的释放仍在 producer 上、原读取返回后执行。取消回调或帧释放可能阻塞，因此独立清理任务保留其 owner。关闭超过配置期限时，consumer 收到 `TimeoutException`，`IsShutdownPending` 保持 true，相关操作返回后再完成释放。此时重复 dispose 共享原关闭任务，不会启动第二个 capture 或提前释放正在使用的资源。此期限不是 native 读取可中断性或硬实时延迟保证。

原始 source 异常通过 `MoveNextAsync` 传播；若尚未被观察，关闭时传播该异常。队列清理会尝试所有帧；后续释放异常不替换已发生的 source 异常。已交付帧始终由 consumer 释放，包括提前结束枚举之后。

The first file adapter fixes the CV_MJPEG backend. Its synchronous `TryRead(false)` result is reported as `NoFrame`, preserving the backend's EOF/error ambiguity. Explicit EOF, timeout, cancellation, disconnected/decode/backend failures are separately exercised with controlled sources. Capture position is the backend's reported millisecond position; decode timestamps use the monotonic `Stopwatch` clock.

## Verification

Windows and Linux each execute the same 30 tests on .NET 8 and 10 with no skips. Every cohort includes 192 queue ownership stress sessions and 64 cancellation/disposal races. Blocking reads, blocking cancellation callbacks and blocking frame cleanup exercise timeout and deferred release. All 15 managed TFMs build; seven contain the internal implementation and eight exclude it. The public API baseline remains 647 types, 7010 members and 41 namespaces; native ABI remains 1.

四组 Windows Full/Mini × .NET 8/10 隔离 NuGet 消费者加载新托管包与原 hosted 5.1.0 原生包，验证三种策略、capture 关闭后的图像所有权和重复释放。共核验 624 个交付帧的像素、128 轮完整/提前结束会话。9832 字节的八帧 32×24 MJPEG 文件还由 Pillow 13.0.0 独立解析和解码。原生包仍绑定 run48233730659 / `2b3942a`；本轮没有原生重编。Linux 测量覆盖纯 managed owner/取消逻辑。

Evidence: [async file ownership receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/video/async-file-5.1.0-evidence.json). Verify a complete repository checkout with:

```powershell
pwsh -NoProfile -File scripts/Test-AsyncVideo51Evidence.ps1
```

The receipt retains original TRX, source/consumer bytes, actual package and loaded-library hashes, candidate SPDX inventory, fixture and independent decoder output. It also retains the first Mini harness assumption failure, the rejected package-version argument and Linux initialization failure before tests. Offline package consumers disable NuGet audit; component/security review and final SBOM approval remain separate.

## Promotion and rollback

### Queue claim serialization correction

The subsequent internal fix serializes a full-queue observation with claiming the oldest dropped frame. Previously, a consumer could take frame0 after a failed write, before the producer removed frame1; the consumer then received `[0, 2]`. The controlled full-queue decision now owns frame0 before a consumer can claim frame1, producing `[1, 2]`. Cancellation drains use the same claim lock. The dropped frame's `Dispose` still executes outside that lock, so blocking release cannot retain the consumer lock or bypass the shutdown deadline.

后续修正使用同一已编译测试程序集对照原包和修复包：原包32项中仅受控drop/claim竞争回归失败，修复包在Windows/Linux的.NET8/10各32/32、零跳过。另一个新增用例在DropOldest释放旧帧阻塞时，确认consumer仍能读取独立排队帧，关闭超时仍保留原owner。15TFM打包及四组Windows Full/Mini真实包消费者通过，复核624帧像素和128轮完整/提前结束会话。来源和候选SPDX绑定本次修复包；原始30项原型证据保持原源码与原包身份。

Queue correction evidence: [retained old/new package comparison](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/video/async-queue-5.1.0-evidence.json). Run `pwsh -NoProfile -File scripts/Test-AsyncQueue51Evidence.ps1` from a complete checkout. This remains an internal prototype; the correction introduces no public API or native ABI changes.

Public async API promotion, arbitrary backend EOF/error diagnosis, stream callback/leave-open handling, camera/network cancellation, broader RID execution and native memory bounds remain open under the [owner ADR](async-video-owner-adr.md). Revert the internal types and their exact historical transition together to roll back; retain original receipts and candidate package identities. The existing 24 product delivery archives keep their original bytes.
