# Runtime Licenses

Runtime packages include this project's license, the OpenCV license, and third-party license files exported by the OpenCV install tree.

runtime 包包含本项目许可证、OpenCV 许可证，以及 OpenCV 安装树导出的第三方许可证文件。

The runtime package license expression is `Apache-2.0`: this project's native wrapper pieces and the OpenCV runtime are both covered by Apache-2.0.

runtime 包的 license expression 为 `Apache-2.0`：本项目 native wrapper 与 OpenCV runtime 均使用 Apache-2.0 许可。

## Staging Rule

`scripts/Stage-Runtime.ps1` copies OpenCV runtime binaries and license files into the runtime package project.

The script prints the copied runtime DLL names so CI logs can be used as packaging evidence.

脚本会打印已复制的 runtime DLL 名称，便于在 CI 日志中核对打包内容。

License source inputs are the repository `LICENSE`, the OpenCV source `LICENSE`, the OpenCV source `3rdparty/ippicv/readme.htm`, and third-party license files from the OpenCV install `etc/licenses` directory.

许可证源输入包括仓库 `LICENSE`、OpenCV 源码 `LICENSE`、OpenCV 源码 `3rdparty/ippicv/readme.htm`，以及 OpenCV install `etc/licenses` 目录中的第三方许可证文件。

Generated package license layout lives under `licenses/`; OpenCV third-party license files are copied into `licenses/opencv-3rdparty`. Full runtime package IDs are `JYPPX.OpenCV.runtime.<rid>` and mini runtime package IDs are `JYPPX.OpenCV.runtime.<rid>.mini`.

生成包的 license 布局位于 `licenses/`；OpenCV 第三方许可证文件会复制到 `licenses/opencv-3rdparty`。full runtime package ID 为 `JYPPX.OpenCV.runtime.<rid>`，mini runtime package ID 为 `JYPPX.OpenCV.runtime.<rid>.mini`。

Runtime package template project: `packaging/runtime/JYPPX.OpenCV.runtime`. Full and mini runtime packages keep the same generated license layout for every configured RID/profile.

runtime package 模板项目为 `packaging/runtime/JYPPX.OpenCV.runtime`。full 与 mini runtime packages 会为每个配置好的 RID/profile 保持相同的生成 license 布局。

For OpenCV install-tree third-party licenses, the script looks for:

对于 OpenCV install tree 的第三方许可证，脚本会查找：

```text
<OpenCV install dir>/etc/licenses
```

and stages those third-party license files under:

并将这些第三方许可证文件暂存到：

```text
packaging/runtime/JYPPX.OpenCV.runtime.<rid>/licenses/opencv-3rdparty
```

That generic path resolves inside the template project to `packaging/runtime/JYPPX.OpenCV.runtime/licenses/opencv-3rdparty` for the selected staged RID/profile.

For package-local license layout and source-input details, see the `packaging/runtime/JYPPX.OpenCV.runtime/README.md`.

包内 license 布局和源输入细节见`packaging/runtime/JYPPX.OpenCV.runtime/README.md`。

Consumer install and package selection start in the [Quick Start](quick-start.md). Local native runtime fallback and staging are covered by the [Linked Runtime Build Guide](linked-runtime-build-guide.md), linked validation is covered by the [Linked Runtime Smoke Guide](linked-runtime-smoke-guide.md), and package-local metadata is documented in the [runtime package README](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/runtime/JYPPX.OpenCV.runtime/README.md).

consumer 安装和 package 选择从 [Quick Start](quick-start.md) 开始。local native runtime fallback 与 staging 见 [Linked Runtime Build Guide](linked-runtime-build-guide.md)，linked 验证见 [Linked Runtime Smoke Guide](linked-runtime-smoke-guide.md)，包内元数据见[runtime package README](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/runtime/JYPPX.OpenCV.runtime/README.md)。

## Image Codec Dependencies

For the current Windows x64 OpenCV 5.0.0 build, image codec related third-party licenses include files for:

- libjpeg-turbo
- libpng
- libtiff
- libopenjp2
- zlib

The exact list is determined by the OpenCV build configuration. CI packaging should always stage from the produced OpenCV install tree instead of relying on a hard-coded list.

具体列表由 OpenCV 构建配置决定。CI 打包时应始终从产出的 OpenCV install tree 暂存许可证，而不是依赖硬编码列表。

## OpenCV 5.1 hosted Windows inventories

The separate manual `windows-x64-51-build-inputs.yml` workflow retains original MSVC compiler, linker and librarian tracking logs before the producer workspace is discarded. It also retains observed source/header, generated input, object and library bytes, original candidate license texts and build declarations. `Collect-Windows51BuildInputs.ps1` binds the snapshot to the actual same-run producer, package hashes and native payload. The archive includes a manifest; both producer and fresh consumer jobs verify every retained entry and the parsed dependency counts. The existing net8/net10 and NativeAOT consumers execute the original packages after snapshot verification.

`Test-WindowsBuildInputRetention.ps1` covers grouped UTF-16 tracking records, malformed paths, archive tampering, workflow boundaries and premature attribution/approval claims. Debug symbols and precompiled caches have metadata only; external Windows/SDK/compiler dependencies are inventoried without copying their files. Retention supplies inputs for a later component review. Candidate license files alone do not prove a component was used, and input collection does not approve complete component attribution, licenses, vulnerabilities or publication.

`Measure-Windows51BuildInputEvidence.py` independently checks original GitHub archive digests and CRCs, every retained source/object/library hash, original UTF-16 tracking groups and their inventory closure, build-to-package DLL equality, and the same-run restored and published consumer bytes. Absolute MSVC paths containing parent segments are resolved for inventory comparison while original tracking bytes remain intact. The durable record and its rejection fixtures are checked by `Test-Windows51BuildInputEvidence.ps1`; add `-RequireArtifacts` to require both original snapshot ZIPs. See [MSVC build-input evidence](release-candidate-closeout.md#opencv-510-msvc-build-input-evidence) for the recorded execution scope.

The [hosted Windows SPDX inventory](release-candidate-closeout.md#opencv-510-hosted-windows-spdx-evidence) covers eight original unsigned archives from three successful build runs: x64/ARM64 managed, Full and Mini, plus x86 managed and Full. It inventories packaged license files and binds all 68 native DLLs to retained producer hashes. Different managed build commits remain separate candidates. The separate [Windows component input graph](release-candidate-closeout.md#opencv-510-windows-component-input-provenance) uses the retained x64 compiler/link inputs; the Linux supplement below and historical Windows 5.0 codec list retain their original scope. Transitive license/vulnerability review and final release approval remain pending.

The Windows graph checks all 2,044 compiled objects, 1,110 static archive members and both Microsoft COFF linker indexes, then follows import-library targets to the 25 packaged DLLs. Full/Mini have 14/10 observed component families. It binds 2,076 official OpenCV/contrib source blobs, preserves 1,919 leading source notices, and records original license files and vendored version declarations. ITT notification sources declare `GPL-2.0-only OR BSD-3-Clause`; both original texts are retained. The declaration records the upstream choice and does not approve a license selection. MLAS and Eigen have no compiler/link inputs in these Windows candidates.

Each profile has 27 JPEG assembly objects built by custom NASM rules. A local build of the fixed NASM 2.16.01 source reproduces all 54 AMD64 COFF objects using the original arguments and official source/include bytes. Comparison ignores only the four-byte COFF timestamp; code, data, symbols and relocations match. The 39 additional official source/include files and reproduced objects are retained separately. Original hosted objects and packages keep their original bytes.

The graph records archive membership and inputs observed by the linker. It does not identify archive members or sections selected into the final DLL. Full component attribution, source-level license review, vulnerability assessment and final SBOM approval remain open. Reproduce with `Reproduce-Windows51NasmInputs.py`, `Collect-Windows51ComponentGraph.py` and `Measure-Windows51ComponentEvidence.py`; verify with `Test-Windows51ComponentEvidence.ps1 -RequireArtifacts` to rederive both graphs from original hosted archives.

## OpenCV 5.1 Windows candidate notice supplements

The original x64 hosted packages do not include every notice required by their observed build inputs. Separate Full/Mini candidates, version `5.1.0-licenses.cbfd80e`, add the original WebP, FLANN and fdlibm notices alongside the complete measured component notice set, project/OpenCV/contrib licenses and the JPEG acknowledgement. The package license points to the bundled `THIRD_PARTY_NOTICES.txt`. The original runtime provenance is retained verbatim and the current provenance identifies the new version and notice files.

The [Windows notice evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-windows-thirdparty-evidence.json) binds the two supplemented archives, independent byte-identical regeneration, SPDX-2.3 documents and four local net8/net10 package-only consumers. Every original native DLL keeps its bytes; only package metadata and the added notices change. The consumers restore all added notices and execute PNG pixels, three-frame MJPG and Full ONNX/Mini negative smoke from application-owned DLLs. This is local execution on a Windows machine with SDKs installed.

Generate candidates with `scripts/New-Windows51ThirdPartyCandidates.py`, then use `scripts/Invoke-Windows51ThirdPartyConsumer.ps1` with a fresh consumer directory outside the repository. `scripts/Test-Windows51ThirdPartyEvidence.ps1 -RequireArtifacts` checks original and supplemented archives as well as retained evidence. The embedded source notices conservatively cover both profiles. Observed inputs, ITT alternative declarations and TIFF `NOASSERTION` retain their measured scope; final member/section attribution, complete source-level license and vulnerability review, hosted reproduction and final release approval remain open.

Windows x64 Full/Mini 新候选包补齐实际输入对应的原始声明，25 个 DLL 字节保持一致。两份包独立重生成一致，net8/net10 四组真实包还原、发布与运行通过；包内保留父级 provenance，并单独标识新版本。该补充不代表完整源码级许可证或漏洞审核、云端重现与正式发布已完成。

## Protobuf 3.19.1 security review for OpenCV 5.1

The [build-bound security review](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-protobuf-security-evidence.json) confirms **CVE-2022-1941 / GHSA-8gq9-2x98-w8hf** in the retained Windows and Linux Full build's Protobuf 3.19.1 static libraries. A bounded 32,902-byte MessageSet input produces 64 unknown payload fields containing 2,097,152 payload bytes through the dynamic parsing route. Each original library has eight failures against the upstream fixed behavior across 18 cases. These negative observations are evidence of the issue, rather than passing security results for the candidates.

An isolated Linux control rebuild applies the three production-file changes from upstream commit `0299c03005fbfe086d8394fb7a873a8a21fe327f`, included in Protobuf 3.19.5. All 18 control cases match the fixed behavior; the amplification case retains one 32,768-byte payload. The control uses a separate source/build directory and is not a runtime package. Original source caches, original libraries and previously produced packages retain their unremediated bytes.

The review retains seven primary repository advisories, Java/Python OSV query snapshots, request metadata, the selected upstream patch, reviewed sources, actual probe binaries, compiler/library/header hashes and raw logs. Their union contains ten distinct CVEs. Language-specific advisories are assessed against the actual C++ build. CVE-2024-2410's primary description places its C++ JSON parser introduction at 4.22.0; this 3.19.1 source predates it, and the JSON utility parser is absent from the measured compilation inputs. This snapshot does not complete the review of Protobuf or other bundled components.

Run `scripts/Test-Protobuf51SecurityEvidence.ps1` to verify the retained review and rejection fixtures; add `-RequireArtifacts` to verify all three actual static-library artifacts. `scripts/Invoke-ProtobufMessageSetProbe.py` compiles the bounded reproducer against an explicitly selected library. Linux probe children have a 512 MiB address-space limit and 10-second CPU limit; all probes have a 15-second timeout. Windows uses bounded inputs and a timeout, without a claimed OS memory limit.

**Release blocker `protobuf-cve-2022-1941` remains open.** Apply a reviewed fix, rebuild affected runtime packages, rerun the security probes and package consumers, and refresh the source/package-bound evidence before clearance. Library-level behavior is demonstrated; reachability through OpenCV ONNX or managed entry points has not been demonstrated. Archive/link-input evidence alone does not prove final selected-member reachability. Notice supplementation and previous consumer smoke results do not remediate this issue.

保留的 Windows/Linux Protobuf 3.19.1 静态库均复现 CVE-2022-1941；独立补丁对照库 18 项通过，现有候选包尚未修复。必须修复并重新构建相关运行时、复测和刷新证据后，才能解除此发布阻断；当前没有证明 ONNX 或托管入口可利用。

## Dedicated Protobuf security rebuild candidates

The [remediation evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-protobuf-remediation-evidence.json) records new local Windows/Linux x64 Full/Mini candidates, version `5.1.0-security.e69f804`. A dedicated builder applies the reviewed three-file upstream fix to fresh official OpenCV/contrib 5.1.0 checkouts. Both actual rebuilt Protobuf libraries pass all 18 fixed-behavior cases, including one 32,768-byte payload for the 32,902-byte amplification input. The backport retains the upstream 3.19.1 version macro. Both profiles share a Full upstream build; a separate minimal upstream build is not claimed.

Twelve native CTests pass across both systems. PE/ELF checks bind the new runtime bytes and dependency closure. Eight fresh NuGet consumers cover Full/Mini on .NET 8 and .NET 10, with zero restore/publish warnings, exact PNG pixels, three MJPG frames and EOF, Full ONNX numerical inference and Mini importer omission. Windows uses installed SDKs without producer-isolation claims; the Ubuntu 22.04 container has no compiler or producer mounts. The candidates retain the parent notice/source-license bytes and archive historical provenance verbatim under `build/pre-security-metadata.zip`; their new provenance identifies the actual security rebuild.

Use `scripts/Apply-Protobuf51SecurityPatch.ps1` and `scripts/Build-Protobuf51RemediatedCandidate.ps1` for this dedicated path. The patch helper rejects source/version/partial-patch drift before changing source files, supports LF/CRLF inputs and is idempotent. `scripts/Test-Protobuf51RemediationEvidence.ps1 -RequireArtifacts` verifies retained build inputs, raw logs, actual-library probes, candidate bytes and consumers. Both systems resumed after successful upstream compilation because the original driver counted forwarding/build-tree CMake configurations alongside the installed target configuration; original logs/input snapshots and both continuation implementations are retained separately.

**The global release blocker remains open.** Default build-flow integration, other RIDs, hosted security rebuilds, complete component review and final release approval remain pending. Original source caches, libraries and packages keep their recorded vulnerable bytes. No OpenCV ONNX/managed exploitability is asserted.

Windows/Linux x64 四份新候选已实际应用补丁并重编，36 项库级安全回归、12 项原生测试和 8 组真实 NuGet 消费者通过。默认生产构建补丁与打包前源码检查已整合并完成 Windows/Linux 验证；其他 RID 与云端安全重编仍待完成；原始包没有被改写，也尚未解除整体发布阻断。

## OpenCV 5.1 Linux candidate supplements

The retained Ubuntu 22.04 build's Ninja graph, valid compiler dependency records and actual static archive members identify 15 third-party components across the 17 upstream modules. The new [local supplement evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-linux-thirdparty-evidence.json) records eight archives, 1,201 compiled objects, 3,079 observed input files and 2,054 checked official Git blobs. It also preserves 1,920 leading source notices. ADE is excluded because no linked archive or compiler input uses it in this build. System shared libraries remain distribution dependencies.

The four isolated preview/headless Full/Mini candidates add original component licenses, the Independent JPEG Group acknowledgement, leading source notices and all 343 Eigen headers observed by the compiler. Their native payloads match the original packages byte for byte. Full includes 15 named components; Mini includes the ten reached by its six upstream modules. Each package has an SPDX 2.3 inventory containing every ZIP entry and build-derived component relationships. The NuGet license metadata points to `THIRD_PARTY_NOTICES.txt`; the original OpenCV/contrib license files are retained under `licenses/`.

The components are Eigen 3.4.0, annoy, FLANN 1.6.10 OpenCV fork, FlatBuffers 25.9.23, HarfBuzz 14.2.1, libjpeg-turbo 3.1.2, libpng 1.6.57, libtiff 4.7.2, libwebp, MLAS, MSCR, OpenJPEG 2.5.4, Protobuf 3.19.1, SoftFloat/fdlibm and zlib 1.3.2. Versions without a vendored release declaration retain their source revision. License declarations are preliminary; libtiff remains `NOASSERTION` with its original license text. The shared leading-notice file also contains notices from source units outside an individual Mini/headless profile.

Reproduce collection with `Collect-Linux51ThirdPartyBuild.py` against the retained producer, then `New-Linux51ThirdPartyCandidates.py` against the original packages. The collector verifies archive member bytes against actual objects, compiler dependency timestamps, official source blobs and the installed ELF's RUNPATH-only transformation. `Invoke-Linux51ThirdPartyConsumer.ps1` checks every restored native/notice/source file in independent package caches. `Measure-Linux51ThirdPartyEvidence.py` writes the package-bound records and SPDX documents; `Test-Linux51ThirdPartyEvidence.ps1 -RequireArtifacts` verifies retained artifacts and rejects 28 negative evidence fixtures.

Ubuntu 22.04, Ubuntu 24.04 and Debian 12 complete 24 package-only executions over net8.0/net10.0, preview/headless and Full/Mini. PNG pixels, three-frame MJPG files, Full ONNX inference, Mini importer omission and headless GUI-failure recovery pass. The candidate versions are `5.1.0-licenses.53a4b3d` and `5.1.0-headless-licenses.53a4b3d`, using the existing preview package IDs. These local supplements do not update the active package matrix. Complete source-level license review, vulnerability assessment, final release SBOM promotion, hosted reproduction and publication remain open.

本轮根据实际编译与链接输入补齐四份 Linux 候选包的第三方原文、JPEG 致谢及 Eigen 对应源，原生库字节保持不变。三发行版 24 组真实还原、编译与运行全部通过；该证据不代表完整源码许可证审查、漏洞审查或正式发布已经完成。

The [default build-flow evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-default-patch-flow-evidence.json) now verifies automatic application through `Build-OpenCV.ps1` and the shared container patch entrypoint. `New-RuntimeInputArtifact.ps1` requires all three fixed Protobuf source hashes before touching an existing artifact directory and records both patches plus their tool hashes. Windows/Linux tests exercise LF/CRLF, retries, 5.0 compatibility, Full/Mini provenance, ten rejected inputs and real CMake configure/build/install ordering. These ordering and artifact fixtures do not constitute another OpenCV binary rebuild. Historical evidence retains its original inputs and artifacts; only exact reviewed producer changes are accepted, with eleven forged-input controls. Other RIDs and hosted security rebuilds remain required.

The Ubuntu and Fedora local producers also validate the exact photo-plus-three-Protobuf modified-file inventory and reject unrelated source changes. Both actual validator implementations are exercised with original, fixed and unrelated-edit fixtures; this adds four producer rejection controls without claiming new distribution builds.

The [Windows x64 hosted security rebuild receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-hosted-protobuf-evidence.json) records run [46587509889](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46587509889) at source commit `6bf8831720eb4839b47aeccb059e1fd8fd45a461`. All five jobs pass: 139 ordered invariant guards, independent official 5.1.0 Full/Mini native builds with six CTests, and six fresh-runner net8/net10/NativeAOT package executions. The four original GitHub artifact archives are bound by their API SHA256 digests; retained MSVC read/write logs bind the three fixed source files to the Full Protobuf archive and that archive to the packaged DNN DLL's link inputs. This records observed compiler/link inputs without claiming final member or section selection.

The exact retained hosted Full `libprotobuf.lib` passes all 18 MessageSet fixed-behavior cases in a separate local Windows probe. The 32,902-byte amplification input retains one 32,768-byte payload. Probe execution is local; native builds and package consumers ran on GitHub-hosted runners. Mini has its own upstream build and omits Protobuf compilation and DNN; retained unbuilt CMake projects and license candidates do not establish use. `Test-HostedProtobuf51Evidence.ps1 -RequireArtifacts` additionally re-audits every original archive, snapshot and published payload. The older vulnerable artifacts remain unchanged. Other RIDs, complete third-party/source review, final release SBOM, signing and 5.1 publication approval remain open, and the global CVE blocker remains present.


The separate manual `windows-51-security-rebuild.yml` workflow covers native Windows ARM64 Full/Mini and Windows x86 Full under WoW64. After each ordinary producer finishes, it checks the reviewed fixed source, retains the actual Full Protobuf library and original compiler/archive/DNN tracking logs, compiles a matching architecture MessageSet probe and runs all 18 cases. Mini records that no Protobuf library was built. Fresh consumers verify the retained snapshot, rerun the exact Full probe executable and consume the same-run packages through the existing net8/net10 smoke checks; ARM64 also publishes and executes NativeAOT. The workflow retains failure output and has read-only repository permission. Its guard exercises 28 rejection fixtures, including wrong architecture and rehashed inner archive tampering. Workflow availability is separate from successful hosted execution evidence; remaining RID and publication gates stay open until actual runs are verified.

The [Windows ARM64/x86 hosted security receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-windows-security-evidence.json) records run [46603369647](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46603369647) at source commit `3c559bf6ff20caec301545167e65c03d13079d1f`. All seven jobs pass: 141 ordered invariant guards; official ARM64 Full/Mini and x86 Full native builds with nine CTests; and eight fresh-runner package consumers, including two ARM64 NativeAOT executions and two x86 WoW64 executions. Both actual Full Protobuf libraries pass all 18 fixed MessageSet cases on their producer and the exact retained probe passes those 18 cases again on a fresh runner (36 producer cases plus 36 replays). Mini independently omits Protobuf and DNN. Six original GitHub artifact ZIPs are bound to API digests; retained source, COFF object architectures, compiler/archive/DNN tracking, package DLLs and raw consumer results are independently checked.

Earlier attempts stopped at the exact SDK workflow inventory and at CustomBuild task logs being read as compiler dependency logs. Their failure/cancellation records remain separate. The corrected SDK audit binds all 13 workflows and 52 setup blocks. CustomBuild logs remain opaque retained bytes; only strict C++ compiler/archive/linker records establish the build chain, and zero-byte task placeholders establish no input. Remaining RID rebuilds, full component review, final SBOM, signing and publication gates stay open; historical vulnerable packages retain their original evidence.

The manual `linux-51-security-rebuild.yml` workflow rebuilds the official 5.1.0 Linux x64 Full upstream with the reviewed Protobuf repair and builds Full/Mini wrappers against that installation. Mini stages only its six modules; it does not claim a separate minimal upstream build. The producer retains the actual 42-object ELF Protobuf archive, the fixed sources and header dependencies, Ninja compiler/archive/DNN commands, and the bounded fixed-behavior probe. Program sections of the linked and installed DNN ELF are compared to account for install-time RPATH rewriting before binding the installed bytes to the package. Three fresh pinned Ubuntu 22.04, Debian 12 and Fedora 44 containers replay the exact probe and independently restore, publish and execute both packages on .NET 8 and .NET 10 without native compilers or producer build directories. This workflow has read-only repository permissions and an explicit preview boundary. Its synthetic snapshot fixtures are parser/tampering checks only; successful hosted execution and original-artifact verification must be recorded separately before this RID security gate is complete.

## OpenCV 5.1 hosted Linux x64 security rebuild

[Hosted run 46623865731](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46623865731) executed source `7ffe66c5d5c6093cebabdeeb42cbf1a8123e1ce2` and passed all five jobs. Its complete 143 declared invariants started and passed in order. The official 5.1.0 Full upstream and Full/Mini wrappers pass six native CTests. The actual 42-object Protobuf ELF archive passes 18 bounded fixed-behavior cases; the exact producer probe passes another 54 cases across three fresh pinned Ubuntu 22.04, Debian 12 and Fedora 44 containers. Those containers independently restore, publish and execute Full/Mini packages on .NET 8 and .NET 10, for twelve successful consumers with zero restore/publish warnings. PNG pixels, three-frame MJPG/EOF, Full fixed ONNX numerical inference and Mini importer omission pass. Pillow independently decodes the twelve retained AVI files and all 36 frames; PNG bytes were checked in process and are not retained as files.

The separate [security evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-hosted-linux-security-evidence.json) binds the four original GitHub artifact digests, fixed sources, observed compiler dependencies, actual archive objects, Ninja compiler/archive/DNN commands, installed DNN bytes, three packages and all native/published consumer bytes. Install-time RPATH changes preserve the linked DNN `.text`, `.rodata` and `.data` sections. This is observed input and byte correspondence, not proof of final linked member or section selection. Full/Mini native packages contain 52/19 entries; the managed package retains fifteen TFMs. Mini uses the Full upstream installation and stages its six modules. Consumers have an SDK, but no native compiler, producer build directory or loader override. These are new unpublished security preview packages at version 5.1.0. Linux security-candidate NativeAOT, other RIDs, complete third-party review, final SBOM, signing, active support and publication remain open; historical packages and their original measurements remain unchanged.

The separate manual `linux-51-security-aot-preview.yml` workflow binds NativeAOT inputs to the exact successful Linux x64 security producer artifact, including its GitHub digest, fixed-library source evidence and Full/Mini package bytes. It reuses the existing native Ubuntu 22.04 AOT publisher and three pinned Ubuntu 22.04, Debian 12 and Fedora 44 consumers without .NET or compilers, with network disconnected before execution. The planned scope is two net10.0 publishes and six actual executions, with SDK 10.0.401 and runtime/ILCompiler/ILLink 10.0.15. Workflow and fixture validation do not establish successful security-candidate AOT execution; that result requires a separate successful run and original-binary verification. Historical AOT and security rebuild evidence retain their original scopes; active support, complete third-party review and publication remain open.

[Security NativeAOT run 46635817183](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46635817183) executed `688331e702d71660d0d886f911d5f8b28711fae2` and passed all three jobs, including the complete 145 ordered invariants. The exact Full/Mini 5.1.0 packages from security rebuild 46623865731 each publish native x64 executables on Ubuntu 22.04 with SDK 10.0.401 and runtime/ILCompiler/ILLink 10.0.15, without restore/publish warnings. Six fresh pinned Ubuntu 22.04, Debian 12 and Fedora 44 containers execute the published applications after network disconnection, without .NET, compilers, producer directories, loader overrides or an external CLR/JIT. Exact PNG pixels, three-frame MJPG/EOF, Full named ONNX numerical inference and Mini importer absence pass. Six retained AVI files and eighteen frames were independently decoded with Pillow; PNG bytes were checked in process and are not retained as files.

The [separate AOT receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-hosted-linux-security-aot-evidence.json) binds original GitHub ZIP digests, the original security-producer ZIP, selected packages and restored package hashes, actual source snapshots, all published bytes, independently parsed x64 ELF dependencies/symbol floors, container mounts/network state and raw execution logs. This closes the measured Linux x64 security-candidate AOT increment. It does not promote active support or establish package-wide AOT, arbitrary-model, camera/network, other-RID, full third-party, final SBOM or release approval claims.

The [Linux package provenance regression](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-linux-package-provenance-evidence.json) records a packaging defect found during strict SPDX generation: the original Full/Mini packages from run 46623865731 have repository URL/type metadata but no Git commit. The generic Linux packer now resolves the source checkout before staging, explicitly passes RepositoryCommit and SourceRevisionId to dotnet pack, and rejects output whose nuspec does not retain the exact authoritative repository and commit. The same packer serves x64 and ARM64; actual new-package validation here covers x64.

A clean checkout of `db44e98dd60d8634734f7e432f3eeac026907b08` packages existing real local patched 5.1.0 binaries into separate Full/Mini candidates. All 52/19 native files match their inputs byte for byte. Both strict SPDX-2.3 write/check pairs pass and cover all 62/29 ZIP entries. The SPDX ZIP reader also preserves a byte array as one PowerShell result, avoiding per-byte object expansion; all eleven original Windows SPDX documents regenerate identically. Retained nuspecs, packer sidecars, exact executed scripts, inventories and raw command logs bind this regression. Historical security evidence reads its executed Git objects, with a rehashed tool-substitution fixture rejected.

This local packaging check does not execute a new native build, hosted rebuild, isolated consumer or AOT run. Original hosted package bytes and evidence remain unchanged and still lack runtime repository commits; valid final SPDX for those hosted runtime packages requires newly built packages. The Linux candidates contain the two upstream project license files; complete transitive notices, component review, final SBOM, signing, active support and publication remain pending.

The first hosted provenance refresh, run 46648552703, passes all 147 ordered invariants and the native producer, but fresh consumer source verification fails because its minimal images lack Git. Both Debian/Ubuntu and Fedora initialization now explicitly install Git and trust only the exact mounted checkout before reading immutable executed source objects. Consumers still reject native compilers/build tools and mount producer inputs and repository read-only. Failed logs and original artifacts are retained; this attempt does not establish successful refreshed consumers.


[Hosted provenance refresh 46653336105](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46653336105) executes `99be0301e0addaff5cc7e0997e5df2a40bed5645` and passes all five jobs: the complete 147 ordered invariants, a full official OpenCV/contrib 5.1.0 native rebuild, six Full/Mini CTests, eighteen actual Protobuf fixed-behavior cases, fifty-four exact-probe replays and twelve Full/Mini .NET 8/.NET 10 consumers across pinned Ubuntu 22.04, Debian 12 and Fedora 44 containers. Exact PNG pixels, three-frame MJPG/EOF, Full fixed ONNX numerical inference and Mini importer omission pass. Twelve retained AVI files and thirty-six MJPG frames were independently decoded; PNG files were not retained. Mini continues to share the Full upstream installation. Consumers have an SDK and Git for immutable source verification, with no native compiler, producer build directories or loader overrides.

The separate [refresh receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-hosted-linux-security-refresh-evidence.json) binds original GitHub artifact digests, actual package/published bytes, executed sources and all three retained nuspecs. Managed and Full/Mini runtime packages now retain the exact authoritative repository URL, type and source commit. The separate [SPDX receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-hosted-linux-security-sbom-evidence.json) binds three strict SPDX-2.3 inventories to these actual packages, all fifteen managed TFM DLL/XML pairs, all 52/19 native entries and each runtime package's two upstream project license files. Strict generation/check, independent ZIP entry SHA1/SHA256/CRC verification and the official SPDX schema pass. These inventories do not establish complete transitive component notices or final release SBOM approval.

The first refresh attempt 46648552703 and all historical package/evidence bytes remain unchanged. Existing security NativeAOT execution remains bound to the older packages from run 46623865731; no NativeAOT execution is claimed for the newly refreshed packages. Complete third-party review, other-RID security work, final SBOM, signing, active support and publication remain pending.

The manual Linux security NativeAOT workflow now selects the separate refreshed-package contract, fixed to package run 46653336105, source `99be0301e0addaff5cc7e0997e5df2a40bed5645` and original producer artifact 15491134168. Input preparation verifies the successful source run, original artifact digest, exact packages and fixed-library snapshot before creating a fresh feed. Historical AOT receipts retain their original bytes and are checked against their executed Git objects. Local input preparation and workflow checks do not establish new hosted AOT success; the refreshed-package AOT boundary remains pending until the new binaries and isolated executions have been measured.

The first refreshed-package AOT attempt 46668221053 fails during Ubuntu package-manager bootstrap before native compilation because the default archive/security HTTP endpoints time out. The refreshed path now uses the official Ubuntu Azure mirror over HTTPS, preserving APT archive-key signature checks. It measures and retains the runner system CA bundle and the generated initialization script; all source indexes must update successfully. Debian also uses HTTPS. The historical generic initializer and its existing evidence remain unchanged. This bootstrap correction does not itself establish successful AOT compilation or execution.
