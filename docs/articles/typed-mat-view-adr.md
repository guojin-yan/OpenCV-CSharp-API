# Typed Mat View ADR

## Status

Accepted for the 5.1.0 P0 boundary. The stable public deliverable is the explicit PixelTypeDescriptor and PixelTypeTraits registry. Conditional Span-capable `MatView<TPixel>` and `ReadOnlyMatView<TPixel>` reference previews are implemented; they are not yet stable cross-target contracts.

## Context

Mat owns a native OpenCV allocation. Current typed APIs expose spans and row accessors after checking the element byte size; that is intentionally useful for generic binary data, but byte-size equality cannot establish an OpenCV depth/channel contract or a color and alpha meaning. A typed view must work for continuous matrices and ROIs with a stride, preserve the Mat owner lifetime, and remain honest about the older target frameworks that do not expose Span<T> APIs.

## Decision

- Pixel traits are a pure managed, immutable allow-list. Every entry records OpenCV depth, channel count, complete element size, alignment, channel-order evidence, alpha mode, and writable eligibility. Unregistered structs fail explicitly.
- Existing raw typed APIs retain their byte-size-only behavior. Tightening them to require registration would be a breaking behavior change for callers that intentionally use their own binary struct layouts.
- The built-in vector types describe storage. Their traits therefore report PixelChannelOrder.Unknown; a CV_8UC3 matrix is not automatically BGR or RGB. An adapter that owns source-format knowledge must state the color and alpha convention itself.
- A public ref struct view is rejected for a stable cross-target API: it cannot be stored, boxed, or used from older target-framework surfaces, and it would split the package contract.
- A public value struct view is rejected for the first release because default values and copies obscure owner/disposal guarantees.
- The preview uses sealed reference views that retain the Mat owner and check its disposed state and native header identity on each memory-exposing operation. `MatView<TPixel>` exposes writes; `ReadOnlyMatView<TPixel>` exposes only reads and owning clone/copy escape hatches. Construction may allocate once; row and pixel operations do not allocate beyond the returned span. Both views are borrowed: disposing a view never disposes the Mat.

## Preconditions for a MatView preview

1. Type, depth, channels, element size, two-dimensional shape, and stride are validated when the view is created; header identity is rechecked before each operation.
2. A continuous matrix may expose one typed span. A non-continuous ROI exposes row access only and never a fabricated cross-stride span.
3. Row/column bounds, offset arithmetic, mismatched/unregistered types, owner/view disposal, and header changes have focused tests. Empty-matrix coverage remains a follow-up because native construction semantics vary by OpenCV build.
4. All 15 package target frameworks compile; the public view is conditionally available only on Span-capable targets. `scripts/Test-TypedMatTargetFrameworks.ps1` records Release builds from net46 through net10.0, while `tools/TypedMatBenchmark` builds on net8.0 and net10.0 and compares MatRowAccessor<T>, MatView<TPixel>, and ReadOnlyMatView<TPixel> over a fixed ROI. Historical 5.0 and three-TFM 5.1 TRX measurements retain their original scope. The supplemental [seven-TFM package lifetime evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/performance/typed-mat-package-lifetime-5.1.0.json) records all nine unchanged `MatViewTests` Fact bodies on netcoreapp3.1 and net5.0 through net10.0, using each delivered package assembly, its matching CLR with roll-forward disabled, and the original 43-DLL Windows x64 Full artifact. These are direct invocations using the original xUnit assertion binaries, not a VSTest/TRX run. All 63 cases passed without skips; actual CLR/corelib, API and loaded native paths/digests, source, build logs and process results are retained. Eight legacy TFMs exclude the view, seven have native verification, and no Span-capable TFM remains compile-only. This local execution does not establish stable cross-target or ongoing EOL runtime support.
5. Copy/array escape hatches are provided. N-D typed views remain unsupported rather than silently flattened. A previously obtained Span cannot be revoked; callers must keep the view and Mat alive for the span lifetime.

The target-framework owner/lifetime review is recorded in [`typed-mat-owner-lifetime-matrix.json`](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/performance/typed-mat-owner-lifetime-matrix.json) and checked by `scripts/Test-TypedMatOwnerLifetimeMatrix.ps1`, including the seven-TFM raw package execution proof and 27 tampering fixtures. Its `stablePromotionAllowed=false` field remains deliberate: broader runner/cross-RID coverage, long-running lifetime review and the unrevocable lifetime of a previously returned Span still constrain the preview.

Reproduce on Windows x64 with the exact delivered managed/native archives and the recorded matching CLR versions installed:

~~~powershell
./scripts/Measure-TypedMat51PackageLifetime.ps1 -WorkDirectory F:/opencv-mat-lifetime-new-run
./scripts/Measure-TypedMatOwnerLifetimeMatrix.ps1
./scripts/Test-TypedMatOwnerLifetimeMatrix.ps1
~~~

Use a new work directory and a separately reviewed evidence refresh; the collector preserves existing receipts. The .NET 3.1/5/6/7 consumer builds retain their SDK end-of-support warnings. These local historical-runtime tests do not add ongoing support for those runtimes.
