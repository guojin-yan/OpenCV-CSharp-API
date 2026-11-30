# OpenCV 5.1 hosted Windows x64 preview

The manual `windows-x64-51-preview.yml` workflow builds Full and Mini from the official OpenCV and opencv_contrib 5.1.0 tag commits. The producer uses Windows x64, Visual Studio 18 Hostx64/x64 and an explicit host=x64 toolset. Both build trees retain the x64 CMake platform, the actual compiler identity and AMD64 PE payloads. Full disables MLAS according to the upstream 5.1 MSVC boundary. Existing local Windows x64 and historical 5.0 evidence retain their measured scope.

Fresh Windows x64 jobs consume their exact same-run managed/runtime package pair. Each profile executes net8.0 and net10.0 managed applications plus a net10.0 NativeAOT/partial-trim/single-file application. The expected checks cover ABI/version, PNG pixels, MJPG frames and EOF, Full fixed ONNX inferences or Mini importer absence, the complete application-local native module closure, JIT state and original package/published bytes. The runners install SDKs, so this does not claim an SDK-free environment.

`scripts/Test-WindowsX6451PreviewWorkflow.ps1` checks the contract, the actual CMake argument parser and package-version normalization, and rejects broadened or incomplete fixtures. A workflow check is not native execution evidence: current-version execution remains pending until a successful hosted run and independent original ZIP/PE/package/media audit are retained. The workflow does not publish or promote active support. Full third-party review, final SBOM, signing, arbitrary models, camera/network backends and package-wide AOT remain separate gates.

Rollback removes the standalone workflow, contract, consumer tooling and guard registrations together. Preserve existing measured Windows packages and evidence.
