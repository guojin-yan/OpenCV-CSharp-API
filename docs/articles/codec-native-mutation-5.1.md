# OpenCV 5.1.0 native decode mutation validation

`V501-FUZZ-001` includes a bounded deterministic decode test against the exact Windows x64 OpenCV 5.1.0 Full and Mini runtime packages. The test runs separately on .NET 8 and .NET 10, using a separate output directory for every profile/framework pair. Before execution, every native DLL in that directory is compared with the package payload by length and SHA-256.

The existing test covers 14 format fixtures, at least 64 byte-replacement decode inputs, and successful PNG/JPEG controls. Admission permits malformed-input rejection by `InvalidDataException` or `OpenCvException`; successful decoded dimensions must stay within 64 × 64. Each process has a 120-second timeout and a 256 MiB sampled process-tree working-set growth budget. This budget is a bounded-run diagnostic and does not prove absence of a long-lived native leak.

The retained [receipt](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/codec/codec-native-mutation-5.1.0-evidence.json) binds package/DLL identities, measured source inputs, tooling and all four raw restore/build/test logs and TRX files in `codec-native-mutation-5.1.0/evidence.zip`. The previous 5.0.0 receipt and scripts retain their historical scope.

Verify a full checkout with:

```powershell
pwsh -NoProfile -File scripts/Test-CodecNativeMutationAllEvidence.ps1
```

For a fresh measurement, supply the exact Full/Mini package and extracted native directory paths to `scripts/Measure-CodecNativeMutation51Evidence.ps1`, plus a scratch directory on the repository drive. All NuGet, CLI, temporary, build and test outputs use that scratch directory. Restore uses NuGet.org explicitly so unrelated user-level local feeds cannot affect this run. Evidence output paths must be new; the script refuses to replace existing evidence.

This increment changes validation tooling only. Public API, native ABI 1 and all existing package/archive bytes are preserved. The matrix covers Windows x64 .NET 8/10. Coverage-guided native fuzzing, continuous/nightly execution, other RIDs and long-duration leak detection remain pending; `V501-FUZZ-001` remains in progress.

本轮使用准确的 5.1.0 Windows x64 Full/Mini 原生包，分别在 .NET 8/10 运行已有的有界解码变异用例。四组输出互相隔离，逐 DLL 核对包载荷；原始 restore/build/test 日志与 TRX 保留在证据 ZIP。旧 5.0.0 收据继续保留原版本范围。此次为固定输入的确定性变异验证；coverage-guided native fuzz、长期 nightly runner、跨 RID 和长期泄漏验证仍待补充。
