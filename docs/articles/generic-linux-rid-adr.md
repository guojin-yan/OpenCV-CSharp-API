# Generic linux-x64 RID Feasibility ADR

## Status

Accepted as a preview-only P0 decision for `V501-RT-004`. This ADR defines the evidence required to evaluate a generic `linux-x64` package. It does not add `linux-x64` to the active package matrix and does not authorize a generic NuGet package.

## Context

The repository currently publishes distro-specific Linux runtime identities. That is intentional: the native artifact, libc boundary, dependency closure, and consumer userspace are part of the support claim. A process being x64 is not enough to select a generic package, and a successful cross-build is not proof that the resulting ELF runs on another distribution.

The .NET RID catalog distinguishes portable RIDs from distro-specific RIDs and warns that RID graph behavior is a compatibility mechanism rather than a substitute for runtime evidence. The repository therefore keeps custom distro RID mappings in [`runtime-distro-rid-graph.json`](../../packaging/runtime/runtime-distro-rid-graph.json), while this feasibility record remains outside the active graph and package matrix.

## Decision

1. Evaluate a future `linux-x64` package against three existing glibc reference targets: Ubuntu 22.04 x64 as the proposed baseline, Debian 12 x64, and Fedora 40 x64 as cross-distribution checks. Each target must pass both Full and Mini contracts independently.
2. Treat glibc `2.35` as a provisional baseline derived from the oldest active glibc reference target, not as a promise. The producer must measure the lowest `GLIBC_*` symbol required by every shipped ELF; the measured symbol floor, not the distro label, controls promotion.
3. Keep `linux-x64` `preview-only` with `packageIdentityAllowed=false` until the producer, package, independent consumer, native smoke, and dependency-closure evidence is complete on all three references. RT-005 may create an isolated package-shaped artifact using the explicit identities `JYPPX.OpenCV.runtime.linux-x64.preview` and `JYPPX.OpenCV.runtime.linux-x64.preview.mini`; these are candidate artifact names, not active package identities, and publication is hard-disabled.
4. Respect the repository RID graph direction: distro-specific RIDs import `linux-x64`, and `linux-x64` imports `linux`; exact RID assets are preferred before imported fallback assets. This graph relationship does not authorize publication or automatic package selection. Package IDs are explicit; managed package does not auto-select a runtime package, and any preview consumer must opt into the generic identity.
5. Preserve separate Full and Mini package contracts. Full evidence cannot promote Mini, and a Mini package cannot inherit Full's optional-module or DNN claims.

## Required Evidence

- Exact host or container userspace, architecture, libc, compiler, assembler, CMake, and .NET SDK identity.
- ELF export/dependency audit for the wrapper and every shipped OpenCV module, including the measured glibc symbol floor.
- Full and Mini ABI/module/payload contracts, with the current 2669-function Full and 527-function Mini wrapper baselines intact.
- Same-run managed/runtime package hashes and an independent consumer that restores only those packages.
- Native loader and representative core/imgproc/imgcodecs/videoio smoke without `LD_LIBRARY_PATH`, producer `PATH`, or runtime-root overrides.
- Dependency closure for glibc, libstdc++, codecs, and optional modules, plus deterministic provenance and rollback records.

## Promotion And Rollback

Promotion requires all three reference distributions, both profiles, and every gate in [`runtime-generic-linux-feasibility.json`](../../packaging/runtime/runtime-generic-linux-feasibility.json). A failed or incomplete target remains distro-specific; no package identity, RID graph entry, support-contract entry, or publication manifest is changed implicitly. The rollback path is the current `runtime-package-matrix.json` with its exact distro-specific package identities.

The same contract is the prerequisite for domestic Linux certification. openEuler, UOS, KylinOS, and other C#/.NET platforms may reuse a generic package only after their own userspace, libc, ABI, and package-consumer evidence is independently recorded. Certification alone must not create a vendor-specific package identity.

## Non-goals

- This ADR does not implement a generic package or alter active package selection.
- The linux-x64 decision does not claim musl, headless, macOS or domestic-platform support. ARM64 has its own preview execution scope below.
- This ADR does not treat CPU feature enumeration, a build flag, or a DNN backend name as GPU/OpenCL or runtime portability evidence.
- This ADR does not adopt a manylinux/PEP 600 promise; the provisional glibc floor is measured from shipped ELF symbols and remains tied to the evidence images.

## Machine Contract

The machine-readable contract is [`runtime-generic-linux-feasibility.json`](../../packaging/runtime/runtime-generic-linux-feasibility.json), validated by [`runtime-generic-linux-feasibility.schema.json`](../../packaging/runtime/runtime-generic-linux-feasibility.schema.json) and [`Test-GenericLinuxFeasibilityContract.ps1`](../../scripts/Test-GenericLinuxFeasibilityContract.ps1). The RT-005 preview matrix is [`runtime-generic-linux-preview-matrix.json`](../../packaging/runtime/runtime-generic-linux-preview-matrix.json), with its own schema and [`Test-GenericLinuxPreviewMatrix.ps1`](../../scripts/Test-GenericLinuxPreviewMatrix.ps1) guard. [`New-GenericLinuxPreviewPackage.ps1`](../../scripts/New-GenericLinuxPreviewPackage.ps1) repackages only a real Ubuntu 22.04 baseline runtime-input into the isolated preview identities; it does not publish or alter the active matrix.

RT-006 uses the same explicit boundary for `linux-arm64`: [`runtime-generic-linux-arm64-preview-matrix.json`](../../packaging/runtime/runtime-generic-linux-arm64-preview-matrix.json) requires a native AArch64 `ubuntu-24.04-arm` host, an Ubuntu 22.04 ARM64 glibc producer container, and independent Ubuntu 22.04, Ubuntu 24.04, and Debian 12 ARM64 consumers. The package identities are `JYPPX.OpenCV.runtime.linux-arm64.preview` and `.preview.mini`; they are candidate artifacts only and never enter the active matrix or publication path.

## OpenCV 5.1 ARM64 hosted preview

Full producer [46390292543](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46390292543) and Mini producer [46390300257](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46390300257) compile the official OpenCV 5.1.0 source on native AArch64 runners in the digest-pinned Ubuntu 22.04 container. Both pass all 119 project guards and 3/3 native CTest checks. Full uses 17 modules, 49 wrapper sources and 2,669 ABI exports; Mini uses 6 modules, 9 sources and 527 exports. The build verifies OpenCV commit `e4f78fbcf1a773fbed69e14500e8b734963eb585`; Full also verifies contrib commit `b67a855188a3d683813731010f6d39ac614733a4`.

Package run [46397002603](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46397002603) creates both preview packages at version `5.1.0` and passes all twelve independent native package consumers: Full/Mini on net8.0/net10.0 across Ubuntu 22.04, Ubuntu 24.04 and Debian 12 ARM64. Consumers select the matching installed SDK, restore from the isolated package feed, build and execute Mat, imgproc, PNG, VideoCapture, Full DNN blob/ML KNN and Mini NOT_LINKED smoke. This does not establish video-file playback, arbitrary model inference, camera/network or optional backend support.

Every consumer checks the actual AArch64 package ELF files, the complete 52/19-file native closure, `.so.501`, exact `$ORIGIN`, direct OpenCV dependencies and zero missing dependencies. Required symbol versions stay at or below GLIBC 2.35, GLIBCXX 3.4.30 and CXXABI 1.3.13. Independent binary parsing verifies all 18/7 canonical ELF files and all 2,669/527 wrapper exports. Runtime package bytes match the original producer file by file.

The [hosted evidence record](../../packaging/runtime/opencv-5.1.0-hosted-arm64-preview-evidence.json) preserves the producer commit `5e7a923212c6371a88394dbd8121c73cec995c9e` and package/consumer commit `b623dd4` separately. Their only source change fixes literal log appending in the ARM64 consumer; native build inputs stay identical. The first package run `46395963569` failed in that logging code and is retained as a failed attempt. GitHub artifact digests, original run metadata, package/native hashes and twelve actual consumer logs bind the final result.

```powershell
./scripts/Test-GenericLinuxArm64Hosted51Evidence.ps1
./scripts/Test-GenericLinuxArm64Hosted51Evidence.ps1 -RequireArtifacts
```

RT-006's hosted preview execution gate is complete. `linux-arm64` remains preview-only; active identity/support promotion, complete third-party review, final release SBOM and publication are separate gates. These Ubuntu/Debian results do not certify other distributions or domestic platforms.

ARM64 的 Full/Mini 源码构建、打包与 Ubuntu 22.04、Ubuntu 24.04、Debian 12 的 net8/net10 共 12 组真实消费已经通过；版本统一为 5.1.0。RT-006 的 hosted 预览验收完成，仍保持 preview-only，不晋升 active 包或正式发布。

## RT-005 Preview Dispatch

The preview chain is an explicit manual dispatch of `.github/workflows/pack.yml`. Set `generic_linux_preview=true`, provide the successful `runtime-input.yml` run IDs in `generic_linux_preview_full_artifact_run_id` and/or `generic_linux_preview_mini_artifact_run_id`, and choose `all`, `full`, or `mini` in `generic_linux_preview_profile`. Each selected profile is bound to its own producer run because the factual Full and Mini artifacts may be produced independently. The producer downloads only `runtime-input-ubuntu.22.04-x64-<profile>`, creates `.preview` runtime identities, and uploads isolated managed/runtime artifacts. Ubuntu 22.04, Debian 12, and Fedora 40 consumers then restore those artifacts and run native smoke independently. The dispatch path has no package-feed or release permission and cannot promote the result automatically.

The historical OpenCV 5.0.0 RT-005 preview execution completed successfully: producer runs `34743816300` (Full) and `34743817633` (Mini) emitted generic provenance and ELF evidence, and pack run `34745046945` generated both isolated preview packages. Ubuntu 22.04, Debian 12, and Fedora 40 Full/Mini consumers all passed restore, build, native loader, and representative core/imgproc/imgcodecs/videoio smoke (Full also passed DNN/ML KNN smoke). The run uploaded six consumer evidence artifacts and deterministic package artifacts. This closes the RT-005 validation gate without changing the decision: `linux-x64` remains `preview-only`, is outside the active package/support/publication matrices, and has no automatic promotion path.

## 中文决策摘要

本 ADR 将 generic `linux-x64` 定义为“只验证、不发布”的 P0 预览边界。Ubuntu 22.04 x64（glibc 2.35）是暂定基线，Debian 12 和 Fedora 40 用于跨发行版检查；Full 与 Mini 必须分别通过 producer、package、独立 consumer、native smoke、ELF 符号下限和依赖闭包证据。RT-005 可以生成带 `.preview` 后缀的隔离候选包，但这些不是 active package identity，发布始终硬禁止。当前不会把 `linux-x64` 加入 active package matrix，也不会让 managed 包隐式选择 generic runtime 包。

历史 OpenCV 5.0.0 候选的 RT-005 执行证据已经闭合：producer run `34743816300`（Full）和 `34743817633`（Mini）均生成了 generic provenance 与 ELF 证据，pack run `34745046945` 生成了两个隔离 preview 包；Ubuntu 22.04、Debian 12、Fedora 40 的 Full/Mini consumer 全部通过 restore、build、native loader 及 core/imgproc/imgcodecs/videoio smoke（Full 还通过 DNN/ML KNN smoke），并上传六份 consumer evidence 与确定性包 artifact。RT-005 的验证任务可标记完成，但决策不变：`linux-x64` 仍是 `preview-only`，不进入 active package/support/publication matrix，也没有自动 promotion 路径。

RID 图的方向是发行版 RID 导入 `linux-x64`，而 `linux-x64` 导入 `linux`；精确 RID 资产优先于导入的 fallback 资产。这个图关系只是 NuGet 资产解析机制，不是兼容性声明。失败时保留现有发行版专用包身份，并将预览证据标记为失败。openEuler、UOS、麒麟、Loongnix 等国产平台仍需在各自 C#/.NET 用户空间中独立完成 ABI、libc、依赖、打包和 consumer 证据，不能由 generic 预览自动推出支持。

## OpenCV 5.1 x64 hosted preview

Full producer [46402824715](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46402824715) and Mini producer [46402831825](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46402831825) independently compile the official OpenCV 5.1.0 source on Ubuntu 22.04 x64. Each passes all 120 project guards, the explicit upstream commit check and 3/3 native CTest checks. Full verifies contrib as well. Full retains 17 modules, 49 wrapper sources and 2,669 ABI exports; Mini retains 6 modules, 9 sources and 527 exports.

Package run [46408417048](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46408417048) builds both isolated `.preview` packages at version `5.1.0`. All twelve independent consumers pass restore, build and actual native smoke: Full/Mini on net8.0/net10.0 across Ubuntu 22.04, Debian 12 and Fedora 40. Each selects its matching SDK and verifies every native file, ELF64/X86-64, `.so.501`, exact `$ORIGIN`, direct OpenCV dependencies and zero missing or external codec/backend dependencies. Actual maximum required symbol versions are GLIBC 2.35, GLIBCXX 3.4.30 and CXXABI 1.3.13.

The [5.1 hosted x64 evidence record](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/runtime/opencv-5.1.0-hosted-x64-preview-evidence.json) binds the original GitHub artifact digests, retained run/job metadata, exact package/native hashes and twelve actual consumer logs. Producer commit `5ce04c55f58b28fe1f8b9928593b9056ce0d6ecb` and package/consumer commit `3ede853449affee0f79ff08b02d518a81dfdd65a` remain separate. Their changes add consumer/tooling evidence; native build inputs remain identical. Independent ELF parsing checks all 18/7 canonical files and 2,669/527 exports, and package native bytes match the original producers.

```powershell
./scripts/Test-GenericLinuxHosted51Evidence.ps1
./scripts/Test-GenericLinuxHosted51Evidence.ps1 -RequireArtifacts
```

Smoke covers Mat, imgproc, PNG, VideoCapture construction, Full DNN blob/ML KNN and Mini NOT_LINKED. It does not establish arbitrary model inference, video-file playback, camera/network or optional backend support. RT-005's current-version hosted preview execution gate is complete; active support promotion, complete third-party review, final release SBOM and publication remain separate gates.

5.1.0 x64 Full/Mini 的独立源码编译、打包与 Ubuntu 22.04、Debian 12、Fedora 40 的 net8/net10 共 12 组真实消费全部通过。旧 5.0.0 hosted 和本地 5.1.0 记录保留原测量版本；generic `linux-x64` 仍为 preview-only，正式发布与 active 支持晋升待后续独立验收。
