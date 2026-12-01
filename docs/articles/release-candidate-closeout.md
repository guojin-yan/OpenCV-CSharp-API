# Release Candidate Closeout

The current candidate is a local, deterministic preflight only. The generated record is `packaging/release/local-release-candidate-closeout.json`; `scripts/Test-ReleaseCandidateFinalCloseout.ps1` verifies its source-set digest, evidence hashes, API/ABI baselines, support contract, and fail-closed release states. Candidate identity is derived only from the normalized source-set SHA-256, so committing an already verified source set does not invalidate the record through a changing Git HEAD.

## OpenCV 5.1.0 Hosted Windows SPDX Evidence

The [hosted Windows package inventory](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-hosted-windows-sbom-evidence.json) binds eight original unsigned archives to their successful x64, ARM64 and x86 build runs. It contains three distinct 15-TFM managed archives, x64/ARM64 Full and Mini, and x86 Full. Managed archives from different source commits retain separate hashes and SPDX namespaces. Ten retained producer archive copies are checked; same-run Full/Mini copies of a managed archive are identical.

Eight SPDX-2.3 documents under `packaging/release/opencv-5.1.0-hosted-windows-sbom/` record every archive entry, SHA1/SHA256, package verification code, source commit, packaged license and OpenCV dependency. Native file hashes match the 68 DLLs recorded by the five original producers. Run `scripts/Test-HostedWindows51PackageSbom.ps1 -RequirePackageArtifacts` to check all original archives and regenerate their documents in check mode. The guard also rejects 29 evidence/document tampering fixtures.

This inventory preserves the scope of the existing hosted consumer evidence. It does not form one final release set or approve build-derived third-party attribution, transitive license/vulnerability review, signing, support promotion or publication.

三种 Windows 架构的八份原始包已分别生成 SPDX 2.3 清单，绑定各自源码提交、成功运行和逐文件哈希。五份 runtime 包的 68 个 DLL 与原 producer 记录一致；不同构建提交的 managed 包分别保留。该项完成候选包清单核验，完整第三方审查与最终发布审批继续独立验收。

## OpenCV 5.1.0 Local SPDX Evidence

The [5.1.0 local package evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-local-sbom-evidence.json) binds one managed package covering all 15 target frameworks and Windows x64 Full/Mini packages to a clean source commit. The three SPDX-2.3 documents are stored under `packaging/release/opencv-5.1.0-local-sbom/`. Each document records the exact unsigned archive SHA256, per-entry SHA1/SHA256, package verification code, source provenance, packaged license files and OpenCV 5.1.0 dependency. Generation is repeated and checked byte-for-byte. Full/Mini native DLL bytes are compared with the verified local 5.1.0 package-consumer payload, and both packages run independent net8.0/net10.0 consumer smoke tests.

Run `scripts/Test-LocalPackageSbom51Evidence.ps1` to check the committed records and documents. Add `-RequirePackageArtifacts` to require the original local `.nupkg` files, re-read every archive entry and rerun the generator in `-Check` mode. A clean checkout can validate the stored evidence without downloading or recreating measured packages.

This is a local Windows x64 subset. It does not complete the release package set, transitive third-party component attribution, vulnerability review, hosted/cross-RID validation, signing or SBOM approval. Final source and package changes require fresh package-bound documents. The stable 5.0.0 procedures and owner exception below remain historical and do not authorize publication of 5.1.0.

[5.1.0 本地包证据](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-local-sbom-evidence.json) 绑定干净源码提交、覆盖 15 个 TFM 的 managed 包与 Windows x64 Full/Mini 包。三个 SPDX-2.3 文档保存于 `packaging/release/opencv-5.1.0-local-sbom/`，包含归档、逐文件哈希、package verification code、源码与许可证证据；重复生成、逐字节检查和 net8/net10 四组消费者运行分别验证。`-RequirePackageArtifacts` 还要求读取原始本地包。该子集不关闭完整发布集合、第三方传递组件归属、漏洞审查、跨 RID、签名或审批；下述 5.0.0 发布流程及维护者例外属于历史，不能授权 5.1.0。

## Local Checklist

The [OpenCV 5.1 performance baseline](performance-5.1-baseline.md) adds twelve isolated harness runs and fourteen median metric groups bound to the current 43-DLL Full package. Its source, archive, DLL and output hashes are checked by `Test-Performance51Evidence.ps1` and included in the closeout. The older 5.0 measurements below remain historical; the new record initializes a 5.1 baseline without a cross-version regression claim.

5.1 性能基线保存十二次隔离进程输出与十四组指标中位数，绑定当前 Full 包及全部 43 个 DLL，并接入 closeout。旧 5.0 记录保留为历史；本次不据此宣称跨版本性能无回归。

- [x] Managed package and runtime package identities remain version-neutral.
- [x] Native full/mini ABI manifests and managed API baseline are generated and checked for deterministic drift.
- [x] The bounded OpenCV 5.0.0 ImgProc map classifies all 203 parsed declarations, with 161 implemented callables, zero measured gaps, 6 intentional omissions, and no repository-wide parity claim.
- [x] Runtime support schema v2 classifies a 34-target package surface as 25 real, 4 compatibility-only, 4 pending, and 1 excluded, with macOS outside the matrix and Android ARM/ARM64 awaiting physical-device evidence.
- [x] The closeout binds successful [OpenCV 5.1 hosted lifecycle evidence](linux-5.1-local-preview.md#hosted-lifecycle-candidates) for Fedora 44 and Alpine 3.23 Full/Mini, with eight independent net8/net10 native executions. Both RIDs remain outside the active package/publication set pending formal promotion.
- [x] Deterministic package normalization runs before the NuGet.org repository-signing boundary.
- [x] The stable-release signing strategy is `nuget.org-repository-signing`; no author certificate or project private key is required.
- [x] Structured and cryptographic verification bind the public Repository signature to owner `GuojinYan` and compare every non-signature payload entry with the frozen unsigned package.
- [x] Formal publication binds the same support-contract-derived package candidate to NuGet.org and GitHub Packages, with exact-byte, public-visibility, and authoritative-repository verification before Release.
- [x] Android x64/x86 Full and Mini single-loader payloads execute package-owned native calls in ABI-matched hosted emulators; retired dual-loader runs are retained only as superseded history.
- [x] Deterministic SPDX-2.3 generation and byte-for-byte check mode are guarded with 17 negative fixtures.
- [x] Provenance, license, runtime payload, change-control, rollback, and read-only public-feed evidence are locally validated.
- [x] .NET 10 SDK resolution, DocFX `2.78.5`, workflow syntax, actionlint, and aggregate invariant checks are local gates.
- [x] Stable managed package validation compares `5.0.0` against the published `5.0.0-preview.1` package API baseline.
- [x] Main Video ECC and TrackerMIL callables are closed, with 138 implemented callables, zero measured gaps, and 7 intentional omissions in the bounded Video partition.
- [x] Hosted `win-x86/full` producer-to-X86-consumer evidence, including artifact digests, PE/I386 closure, and the WoW64 probe.
- [ ] Final-commit package-bound SPDX-2.3 documents and dry-run publication bundle.
- [x] Protected `nuget-production` Environment and API-key custody are configured; no secret value is recorded in source, logs, or review artifacts.
- [x] Designated publisher `Guojin Yan` and the explicitly authorized, version-bounded stable `5.0.0` single-maintainer exception with approver recorded as `not-available`.
- [ ] Public visibility and authoritative repository link for every package in the final support-contract-derived candidate.
- [x] Auditable stable-release owner risk acceptance explicitly records that no independent reviewer is available; exact candidate bytes still require a separate dry-run token authorization.
- [ ] Exact candidate publication authorization, stable Release, and public installation verification.

## Stop Conditions

Stop immediately on source or artifact hash drift, synthetic runtime inputs in a publish-capable path, incomplete PE/ELF closure, producer/search-path overrides, missing license or provenance evidence, a non-Repository or wrong-owner NuGet signature, payload drift outside `.signature.p7s`, private or incorrectly linked GitHub Packages, GitHub package byte drift, unapproved SBOM/publication state, missing Environment approval, or any attempt to publish from the compilation mirror.

## OpenCV 5.1.0 MSVC build-input evidence

The separate record `packaging/release/opencv-5.1.0-windows-build-inputs-evidence.json` binds Full/Mini snapshots to a manual, read-only Windows x64 build run. Original producer manifests, MSVC input manifests, retention summaries, consumer records, execution logs and run metadata are retained under the matching directory. Large original GitHub archives, NuGet packages and nested input ZIPs remain under the record's ignored `artifacts/` paths.

The independent collector checks original artifact digests/CRCs, the exact retained entry set and hashes, UTF-16 tracking groups and every observed input's presence in either the internal or external toolchain inventory. It verifies all 25 original build/package DLL bindings and six same-run net8/net10/NativeAOT consumers, including restored package and published native bytes. The recorded full invariant execution belongs to its original source commit; the additional evidence guard is separately validated. Failed earlier validation/retention runs remain failures in the record.

Run `pwsh -NoProfile -File scripts/Test-Windows51BuildInputEvidence.ps1` to verify retained evidence and rejection fixtures. Use `-RequireArtifacts` to require and verify both original snapshot ZIPs. Input retention supports subsequent component attribution; complete component/license/vulnerability review, final SBOM approval, signing, support promotion and publication remain pending.

本项保存实际 Windows x64 Full/Mini 编译、链接和静态库输入，并绑定同一 run 的包与消费者。原始跟踪日志字节保留，绝对路径中的父目录段仅在清单比对时归一化。输入采集不等同于第三方组件、许可证、漏洞或正式发布审核完成。

## OpenCV 5.1.0 Windows component input provenance

`packaging/release/opencv-5.1.0-windows-components-evidence.json` binds the actual x64 MSVC inputs to Full/Mini component graphs, official source blobs and original notices. The graphs retain every compiler read/write pairing, original archive-member/object hash and both COFF symbol indexes, linker input and transitive import-library relationship. They cover 2,044 objects, 1,110 static-library members and all 25 packaged DLLs. Full/Mini reach 14/10 component families; 2,076 official source blobs and 1,919 leading source notices are recorded.

Custom NASM rules lack CL tracking logs. The separate local reproduction builds NASM 2.16.01 from commit `d41598b3359d39c14e80f56bd8c3749f1d097932` and verifies all 54 JPEG assembly objects against hosted originals. Only the four-byte COFF timestamp differs. The original source argument is preserved, including its COFF auxiliary symbol; source, include and reproduced object bytes are retained. This supplement does not rewrite hosted packages or claim a new hosted build.

Run `pwsh -NoProfile -File scripts/Test-Windows51ComponentEvidence.ps1` for retained graphs, source/notice bindings and rejection fixtures. Add `-RequireArtifacts` to independently parse the original static libraries and rederive both graphs from original snapshots. Archive membership and linker inputs do not prove final member/section selection; complete attribution, license/vulnerability review, final SBOM approval and publication remain pending. See [runtime licenses](runtime-licenses.md#opencv-51-hosted-windows-inventories) for scope and component declarations.

## OpenCV 5.1.0 Windows notice supplement candidates

The [notice supplement evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-windows-thirdparty-evidence.json) records two local prerelease packages derived from the successful hosted MSVC input-retention build. Full/Mini add the observed component notices missing from the exported install license directory, including WebP, FLANN and fdlibm, plus original project/OpenCV/contrib licenses and the JPEG acknowledgement. All 25 native DLLs remain byte-identical to the parent archives. Four metadata entries update the package identity, license reference, content types and current provenance; the original provenance is retained verbatim.

The two archives regenerate byte-for-byte. Their SPDX-2.3 inventories preserve individual file hashes, archive verification codes and observed build-input relationships without claiming final member/section selection. Four fresh-cache local net8/net10 consumers restore the supplemented versions and their added notices, then run PNG, MJPG and Full ONNX/Mini negative checks from application-owned native DLLs. `scripts/Test-Windows51ThirdPartyEvidence.ps1 -RequireArtifacts` verifies original/candidate archives and retained execution records. These candidate supplements do not approve full source licensing, vulnerability review, hosted reproduction, final SBOM or publication. See [Windows notice supplements](runtime-licenses.md#opencv-51-windows-candidate-notice-supplements).

## OpenCV 5.1.0 Protobuf security finding

The [Protobuf security evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-protobuf-security-evidence.json) binds the actual retained Windows/Linux Full-build Protobuf 3.19.1 libraries to the prior MSVC component graph and Linux build evidence. Both original libraries reproduce CVE-2022-1941, with eight fixed-behavior failures each across 18 bounded cases. A separate Linux control rebuilt with upstream fix `0299c03005fbfe086d8394fb7a873a8a21fe327f` passes all 18 cases. The control is not a runtime candidate; previously produced packages remain unremediated.

`scripts/Test-Protobuf51SecurityEvidence.ps1 -RequireArtifacts` checks the three libraries, retained advisory/source/binary/log closure, upstream patch application, probe results and rejection fixtures. The final closeout adds blocker `protobuf-cve-2022-1941`, status `remediation-and-rebuild-required`. Clearance requires reviewed remediation, rebuilt affected runtime packages, security and consumer retesting, and refreshed package-bound evidence. The closeout guard rejects premature clearance or claims that the original candidates are remediated. See [the security review scope](runtime-licenses.md#protobuf-3191-security-review-for-opencv-51) for advisory assessments and the distinction between confirmed library behavior and unproven OpenCV ONNX/managed exploitability.

## Current Stable Package Contract

The current release channel uses strict pack input `5.0.0.0` and normalized NuGet identity `5.0.0`. `5.0.0-preview.1` is already published and immutable, so its package identities, hashes, tag, and Release cannot be reused for the corrected ML runtime. The pack scripts accept exactly four numeric source components plus an optional lowercase SemVer prerelease suffix. Missing revision components, uppercase or malformed labels, numeric prerelease identifiers with leading zeroes, build metadata, OpenCV version drift, and package revision drift fail before `dotnet pack` runs.

Local real-input win-x64 full and mini stable-candidate packages have passed release preflight, exact artifact inspection, isolated restore/build, and package-owned native smoke. Full proved `core,imgproc,imgcodecs,videoio,dnn`; mini proved `core,imgproc,imgcodecs,videoio,not_linked`. These are local candidate-path results, not publication approval. Final normalized unsigned package bytes and hashes must be regenerated from the final release commit before dry-run review or upload.

After rebuilding the normalized unsigned packages from the final release commit, generate one SPDX document per exact package and immediately verify it with `-Check`:

```powershell
pwsh -NoProfile -File ./scripts/New-ReleasePackageSbom.ps1 -PackagePath <normalized-unsigned.nupkg> -SourceCommit <40-hex-final-commit> -Created <factual-UTC-timestamp> -OpenCvVersion 5.0.0 -OutputPath <package.spdx.json>
pwsh -NoProfile -File ./scripts/New-ReleasePackageSbom.ps1 -PackagePath <normalized-unsigned.nupkg> -SourceCommit <40-hex-final-commit> -Created <same-factual-UTC-timestamp> -OpenCvVersion 5.0.0 -OutputPath <package.spdx.json> -Check
pwsh -NoProfile -File ./scripts/Test-ReleasePackageSbom.ps1
pwsh -NoProfile -File ./scripts/Test-NuGetPublicationManifest.ps1 -ManifestPath <input-manifest.json> -SourceCommit <40-hex-final-commit> -PackageVersion 5.0.0 -OutputPath <publication-manifest.json>
pwsh -NoProfile -File ./scripts/Test-ReleaseChangeControlRecord.ps1 -PackageRoot <package-root> -SbomRoot <sbom-root> -OutputPath <release-change-control.json> -Created <same-factual-UTC-timestamp> -ExpectedPackageCount 26
pwsh -NoProfile -File ./scripts/Test-ReleaseChangeControlRecord.ps1 -PackageRoot <package-root> -SbomRoot <sbom-root> -OutputPath <release-change-control.json> -Created <same-factual-UTC-timestamp> -ExpectedPackageCount 26 -Check
pwsh -NoProfile -File ./scripts/New-NuGetPublicationBundle.ps1 -PackageRoot <package-root> -SbomRoot <sbom-root> -ChangeControlPath <release-change-control.json> -SourceCommit <40-hex-final-commit> -PackageVersion 5.0.0 -Created <same-factual-UTC-timestamp> -PublicationManifestPath <publication-manifest.json> -OutputPath <nuget-publication-bundle.json>
```

The generators reject signed or nondeterministically normalized inputs, repository/source drift, unsafe archive entries, synthetic runtime provenance, version/OpenCV/license drift, and stale SBOM bytes. The change-control record classifies exact packages as `current-unsigned-candidate`, SBOMs as `generated-unapproved`, and signing as `repository-signing-pending`. `New-NuGetPublicationBundle.ps1` emits a candidate-specific `publish-nuget:sha256:<hash>` token that binds both public registries. A dry run keeps publication phases false. The upload run uses `publish=true` only with that exact token and the protected `nuget-production` Environment. The normal approval path requires named distinct publisher/approver identities. The explicitly authorized stable `5.0.0` path requires `single_maintainer_exception=true`, publisher `Guojin Yan`, approver `not-available`, dispatcher `guojin-yan`, and an exact candidate token; it records explicit owner risk acceptance and cannot authorize another version. After all GitHub package pages are Public, a separate run uses `verify_publication=true` and may use `create_github_release=true`.

NuGet.org adds the primary Repository signature only after upload. `Test-NuGetRepositorySignedPackage.ps1` runs `dotnet nuget verify --all`, uses `NuGet.Packaging` to require a Repository signature from `https://api.nuget.org/v3/index.json` owned by `GuojinYan`, requires a trusted timestamp, and compares every unsigned payload entry byte-for-byte. The public package SHA256 is expected to differ because `.signature.p7s` is added; both prepublication and repository-signed hashes remain evidence. GitHub Packages must return the exact reviewed unsigned archive SHA256, be Public, and link to `guojin-yan/OpenCV-CSharp-API`. GitHub Release creation is downstream of both 26/26 verification jobs and attaches the repository-signed packages, unsigned-payload SPDX documents, normalized publication manifest, and both registry verification reports.

当前发布渠道使用严格打包输入 `5.0.0.0`，对应 NuGet 规范身份 `5.0.0`。`5.0.0-preview.1` 已公开发布且不可覆盖，因此不能复用其包身份、hash、tag 或 Release 来承载修正后的 ML runtime。使用真实 win-x64 输入生成的 full/mini 包已通过 release preflight、产物检查、隔离还原/构建和包内 native smoke；这些结果只证明本地稳定版路径，不代表精确候选已获发布授权。dry-run 审核或上传前，必须基于最终 release commit 重新生成并核对最终规范化未签名包字节与哈希。

最终提交的规范化未签名包生成后，必须为全部 26 个候选包生成并 `-Check` SPDX-2.3、完整 publication manifest、durable change-control 和 NuGet publication bundle。集合只能包含一个 managed 包和 `realSupport` 中的全部 25 个 runtime 包；compatibility-only、pending、excluded 与 synthetic 目标必须失败。状态分别保持 `current-unsigned-candidate`、`generated-unapproved` 与 `repository-signing-pending`。首次 `publish-nuget.yml` dispatch 只生成绑定两个 registry 的精确授权 token；正式上传必须回填该 token 并通过 `nuget-production` Environment。常规路径要求不同的 publisher/approver；本次明确授权且仅限稳定版 `5.0.0` 的例外必须使用 `single_maintainer_exception=true`、publisher `Guojin Yan`、approver `not-available`，由 `guojin-yan` 发起并使用精确 candidate token，在决策记录中明确接受没有独立审核的风险；该例外不能授权其他版本。随后将全部 GitHub package 页面逐项设为 Public，再单独运行双源验证与 Release。NuGet.org 包要求 Repository signature、owner `GuojinYan`、可信 timestamp 以及除 `.signature.p7s` 外的 payload entry 全部逐字节一致；GitHub Packages 要求精确 unsigned SHA256、Public 可见性和正式仓库关联。

## Blocker Ledger

The local candidate remains `locally-validated`, unsigned, and unpublished, with signing state `repository-signing-pending`. The protected `nuget-production` Environment and secret custody are already configured. The stable `5.0.0` owner risk exception is approved in principle, but the refreshed final package/SBOM bundle and its exact dry-run authorization token still require separate candidate-specific authorization. GitHub Packages public visibility and both post-upload verification proofs also remain required. Long-term gaps remain Fedora 44/Alpine 3.23 formal lifecycle promotion and complete third-party review, Android ARM/ARM64 physical-device evidence, macOS matrix decisions, repository-wide API implementation, and unmeasured upstream surfaces; none is silently promoted into support.

The [dedicated security rebuild evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-protobuf-remediation-evidence.json) now adds four new local x64 Full/Mini runtime candidates for Windows and Linux. Both rebuilt libraries pass 18 cases, all 12 native CTests pass and eight .NET 8/10 package consumers pass with zero restore/publish warnings. Original notice/source-license bytes and historical metadata are retained. Both continuations preserve their original successful upstream builds and separately record the corrected configuration-selection implementations. `Test-Protobuf51SecurityPatch.ps1` and `Test-Protobuf51RemediationEvidence.ps1` are registered in the aggregate. Default production patch application and pre-artifact source validation are now integrated and verified on Windows/Linux. Remaining RIDs and hosted security rebuilds are still required; the nine-blocker ledger and publication-disabled state remain in force.

The [default source-patch-flow evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-default-patch-flow-evidence.json) preserves both platforms' executed fixture inputs and raw logs. Its two guards are included in the aggregate and final closeout. An exact transition manifest binds the previous producer scripts to the current implementation, while the historical source/package records and vulnerable binary bytes remain unchanged. The new checks validate patch ordering and source provenance; they do not claim fresh hosted or additional RID builds.

The Ubuntu and Fedora local producers also validate the exact photo-plus-three-Protobuf modified-file inventory and reject unrelated source changes. Both actual validator implementations are exercised with original, fixed and unrelated-edit fixtures; this adds four producer rejection controls without claiming new distribution builds.

The [Windows x64 hosted security rebuild receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/release/opencv-5.1.0-hosted-protobuf-evidence.json) records run [46587509889](https://github.com/guojin-yan/OpenCV-CSharp-API/actions/runs/46587509889) at source commit `6bf8831720eb4839b47aeccb059e1fd8fd45a461`. All five jobs pass: 139 ordered invariant guards, independent official 5.1.0 Full/Mini native builds with six CTests, and six fresh-runner net8/net10/NativeAOT package executions. The four original GitHub artifact archives are bound by their API SHA256 digests; retained MSVC read/write logs bind the three fixed source files to the Full Protobuf archive and that archive to the packaged DNN DLL's link inputs. This records observed compiler/link inputs without claiming final member or section selection.

The exact retained hosted Full `libprotobuf.lib` passes all 18 MessageSet fixed-behavior cases in a separate local Windows probe. The 32,902-byte amplification input retains one 32,768-byte payload. Probe execution is local; native builds and package consumers ran on GitHub-hosted runners. Mini has its own upstream build and omits Protobuf compilation and DNN; retained unbuilt CMake projects and license candidates do not establish use. `Test-HostedProtobuf51Evidence.ps1 -RequireArtifacts` additionally re-audits every original archive, snapshot and published payload. The older vulnerable artifacts remain unchanged. Other RIDs, complete third-party/source review, final release SBOM, signing and 5.1 publication approval remain open, and the global CVE blocker remains present.
