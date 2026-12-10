# Linux Async File Preview / Linux 文件异步读取预览

The public `VideoFileFrameReader` preview has executed with the unchanged managed 5.1.0 archive and the original Linux Full/Mini native candidate archives on Ubuntu 22.04.5 LTS x64. The native framework matrix is .NET 8.0.34 and 10.0.12, with roll-forward disabled. This supplements the [Windows file preview](async-file-video-preview.md); it does not promote the API to stable support.

| Linux native case | Result |
| --- | --- |
| Full, net8.0 / CLR 8.0.34 | Passed |
| Full, net10.0 / CLR 10.0.12 | Passed |
| Mini, net8.0 / CLR 8.0.34 | Passed |
| Mini, net10.0 / CLR 10.0.12 | Passed |

四组普通应用程序集调用公开 API，未使用测试 friend assembly。每组验证三种队列策略、capture 关闭后的独立 Mat 像素、重复释放、32 轮完整读取或提前退出、损坏第二个索引 JPEG 的 `DecodeError` 和预取消 token。共核验 624 个主要交付帧和 128 轮会话；损坏文件可能先交付的一个有效帧单独记录。正常三策略的像素摘要与原 Windows 固定输入测量一致。

## Exact packages and environment

The managed archive is the previously delivered `JYPPX.OpenCV.CSharp.API` 5.1.0 from implementation `ac50599`, SHA256 `d2c92ca3a32c1a92cad4b74a39ab3dad620ffa6f9cd96fa47b9257285889b4f8`. No managed or native package was rebuilt for this supplement. The API baseline remains 653 types, 7044 members and 41 namespaces; native ABI remains 1.

The Linux archives retain their original candidate versions:

- `JYPPX.OpenCV.runtime.linux-x64.preview` / `5.1.0-libpng.8488544`
- `JYPPX.OpenCV.runtime.linux-x64.preview.mini` / `5.1.0-libpng.8488544`

Their original local build records explicitly include base `8488544` plus the archived worktree inputs. The later evidence commit is not substituted for that build identity. Original candidate SPDX inventories, archive hashes and every loaded OpenCV/wrapper library checksum are bound to those earlier records. Fifty actual loaded Linux native file identities and eight isolated NuGet archive copies were checked. The loaded library reports OpenCV 5.1.0 and ABI 1 in every process.

验证容器断网、根文件系统只读，运行应用和临时输出位于 E 盘工作区。`/usr` 与 `/opt` 借用保留的 Ubuntu 工具环境，包含编译工具和系统依赖；这是实际 Linux 原生消费测量，不是独立于 producer 工具环境的认证。其他发行版、其他 RID、headless 包和 Linux 上另外五个现代 TFM 的原生执行仍需各自验证。先前 Linux 纯托管单测与 Windows 七个现代 TFM 的原生结果保留原测量范围。

## Use and ownership

Restore the matching Linux candidate archive together with the exact managed preview archive from an isolated feed/cache. Earlier 5.1.0 managed archives lack this public API. The reproducible application source is `scripts/fixtures/async-linux51-consumer`; it targets linux-x64 and net8.0/net10.0. Its generated runtime configuration must select the exact installed CLR patch and keep `RollForward=Disable` when reproducing the measurement.

The reader fixes the CV_MJPEG backend and accepts an existing Motion JPEG AVI path. Dispose every delivered `VideoFrame`. A delivered image remains valid across later reads and capture release until its frame is disposed. Queue capacity bounds unclaimed frames; it does not bound decoder allocation or consumer retention.

Keep the input file unchanged. The retained `FileStream` sharing mode is not a Linux immutability or filesystem snapshot guarantee. Indexed EOF means that every frame in this fixed backend's parsed index was decoded. A false/empty read before that boundary is `DecodeError`; this rule does not diagnose arbitrary backends or invalid bytes outside the parsed index.

取消停止 managed 交付并清理未交付帧。同步 native `Read` 的可中断性没有得到证明。关闭超时继续保留 owner；调用 `DisposeAsync` 后可用 `WaitForShutdownAsync` 等待最终清理，取消这个等待不会提前释放仍在使用的资源。相机、网络流、通用 EOF/超时诊断和硬实时关闭期限仍不在本预览范围内。

## Recheck

```powershell
pwsh -NoProfile -File scripts/Test-AsyncLinux51Evidence.ps1
```

The [Linux execution receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/video/async-linux-5.1.0-evidence.json) retains the actual commands, compiled consumer identities, stdout/stderr, source, runtime configuration and environment records. It references the immutable original managed/native package proofs. Archive byte inventories, exact loaded paths and semantic negative fixtures prevent an unexecuted or mismatched consumer from being accepted. Formal publication, final SBOM approval and active platform promotion remain separate release gates.
