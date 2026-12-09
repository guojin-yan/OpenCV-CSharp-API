# libpng stream lifecycle review

The official OpenCV 5.1.0 source vendors libpng 1.6.57. The retained Windows Full/Mini compiler-input graphs and Linux Full build record bind `pngrutil.c` to that source. The primary advisory [GHSA-qvg3-h654-xq3j / CVE-2026-46675](https://github.com/pnggroup/libpng/security/advisories/GHSA-qvg3-h654-xq3j) includes 1.6.0 through 1.6.58 in its affected range and identifies 1.6.59 as fixed. Its affected application sequence ends a sequential read before starting to read image rows.

The reviewed `grfmt_png.cpp` sequential path calls `png_read_update_info`, `png_read_image`, then `png_read_end`. The advisory explicitly excludes applications that read image rows before ending the read. This source observation is limited to the recorded call site; it is not a complete call-path audit or proof of managed exploitability or absence. The [review receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-libpng-review-evidence.json) preserves all thirteen primary repository advisory snapshots, request times, the exact upstream fix, official codec source identities and the actual build-input bindings.

The optional `Apply-LibPng51StreamPatch.ps1` helper applies upstream commit `aa77ef38c17ab2fc1b41bec09fb973c6a386641d` with only the source path projected under `3rdparty/libpng`. It clears zlib input/output pointers and counters when releasing the inflate stream. It accepts only the exact reviewed original or patched source/header, verifies the patch digest, supports LF/CRLF inputs, is idempotent, and rejects source/header/version/patch drift before changing input. `-CheckOnly` verifies already patched source. The backport retains the 1.6.57 version macro; it does not upgrade all of libpng to 1.6.59.

Four isolated static-library builds cover original/patched sources on Windows x64 and Linux x64. Each decodes three ordinary, valid one-pixel PNGs carrying compressed text, international text or an ICC profile, and checks exact RGB bytes. After header parsing the check compares internal pointers to null without dereferencing them, then reads all rows before ending the read. Original controls report three failures against the stricter detached-buffer contract on each platform while still decoding correctly. Patched controls pass all six lifecycle checks and preserve all twelve pixel decodes. No malformed input, affected read sequence or memory-corruption reproducer is used. Original build stderr, including NMake's ignored-parallelism notice, is retained.

Verify the retained evidence and patch rejection fixtures:

~~~powershell
./scripts/Test-LibPng51ReviewEvidence.ps1
~~~

To reproduce isolated controls, extract `original/`, `patched/`, and `fixtures/` from the proof archive into a fresh directory. The archive retains the measured original source set and patched `pngrutil.c`; copy the original tree to `patched/` before replacing that one file. Copy `scripts/fixtures/libpng51-stream/*` into the same directory and run `run-controls.py`. Windows requires VS 18 Community/MSVC and CMake; Linux requires a C compiler and CMake. The two output directories are kept separate and existing results are never overwritten.

Default production-flow integration, rebuilt OpenCV runtimes/packages, all-RID consumers and broader component review remain required follow-up work. This helper and isolated library control do not remediate any delivered runtime package. Original packages, Protobuf remediation evidence, existing support classifications and the nine release gates retain their recorded state.

本轮核对官方 libpng 1.6.57 受影响版本范围、实际 Windows/Linux 构建输入及 OpenCV 顺序解码调用；当前被审查路径先读完图像行，再结束读取，不属于公告列出的触发顺序。新增原样上游补丁工具与两端隔离库对照：12 次有效 PNG 像素解码保持正确，补丁版 6 项流清理状态检查通过，旧版 6 项不满足更严格清理契约。此处没有复现内存破坏或证明托管入口可利用；默认构建接入、实际 runtime 包重编和更广审查仍待完成。
