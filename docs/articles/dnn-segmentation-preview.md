# CPU ONNX semantic segmentation preview

`DnnSegmentationModel` composes a private `Net` with an explicit CPU/OpenCV contract. It verifies the ONNX byte SHA256 before native loading and retains caller-declared source, license and preprocessing revision through `DnnModelProvenance`. No model is downloaded. These declarations do not constitute a license or accuracy audit.

Supply a positive input size, float32 NCHW `Image2BlobParams`, an exact input/output name, 1/3/4 image channels, class labels in score-channel order, the expected model-output width/height, and a maximum explicit batch size. This preview accepts direct image resizing (`DnnImagePaddingMode.None`); crop and letterbox settings are rejected. Input `Mat` values are borrowed and must stay alive and unchanged during inference. Calls and disposal are serialized around the private network.

```csharp
var options = new DnnSegmentationModelOptions(
    new DnnModelProvenance(expectedSha256, modelSource, modelLicense, "preprocessing-v1"),
    "input", "scores",
    new Image2BlobParams(new Scalar(1.0 / 255), new Size(320, 240)),
    3, new Size(320, 240), new[] { "background", "foreground" });
using var model = DnnSegmentationModel.FromOnnx(modelBytes, options);
DnnSegmentationResult result = model.Segment(image);
int[] classIndices = result.ClassIndices; // independent row-major managed copy
using Mat mask = result.CreateClassMask(); // new caller-owned CV_32SC1 matrix
```

The names, sizes, labels and preprocessing above are illustrative; callers must use their own model's exact contract. The output must be single-channel float32 NCHW `[batch,class,height,width]`. The wrapper checks rank/type/element count and unpacks the **actual tensor** using existing `ImagesFromBlob`, checking batch length and every image's channels, rows and columns. Equal element counts do not excuse a different N/C/H/W shape. The OpenCV image-channel limit bounds classes to 1–512. Native unpack failures are `Shape` errors and retain the original exception as `InnerException`. Forward/backend failures keep their native exception.

Every score must be finite, including scores for losing classes and the last batch image. Each mask pixel is the class with the highest raw score; ties select the lowest index. Scores are discarded after validation. No threshold, softmax, calibration or probability claim is applied. A failed shape/type/value check rejects the entire batch, and all temporary blob, forward-output and unpacked image owners are released.

Results own managed masks and need no disposal. `ClassIndices` and `Labels` return independent copies; every `CreateClassMask()` returns a separate matrix to dispose. Results remain usable after input/model disposal and later inference. Masks remain in `OutputSize` model coordinates. No mask interpolation or inverse transform to the original image is performed; applications must explicitly choose their coordinate mapping and nearest-neighbor class-index resizing when needed.

The repository's 185-byte dynamic-batch Identity fixture exercises this wrapper without weights or downloads. `packaging/dnn/segmentation-5.1.0-evidence.json` records candidate-package tests and isolated Full/Mini consumers. The API is additive on all 15 package TFMs; legacy .NET Framework compilation is distinct from native execution on modern CLRs. Original Windows/Linux runtime packages are reused without rebuilding native code; ABI1 and export manifests are unchanged.

This is a managed composition, with its own provenance and mask contract. Upstream `Model`/`SegmentationModel` handle overloads remain intentionally omitted in the parser map. Detection, crop/letterbox inversion, arbitrary-model accuracy, GPU/NPU, quantization, wider RID validation, stable promotion, final SBOM approval and publication remain separate gates. See the [model wrapper ADR](dnn-model-wrapper-adr.md).
