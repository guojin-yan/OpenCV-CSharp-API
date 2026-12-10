# CPU ONNX classification preview

`DnnClassificationModel` composes an exclusively owned `Net` into a synchronous image classifier. It verifies the supplied ONNX bytes against `DnnModelProvenance.ModelSha256` before loading. Source, license and preprocessing revision are caller declarations; the library downloads no assets and does not audit a model license.

```csharp
var provenance = new DnnModelProvenance(modelSha256, modelSource, modelLicense, "rgb224-v1");
var preprocessing = new Image2BlobParams(
    new Scalar(1.0 / 255.0), new Size(224, 224), swapRB: true);
var options = new DnnClassificationModelOptions(
    provenance, "input", "scores", preprocessing, 3, classLabels, maximumBatchSize: 8);
using (var classifier = DnnClassificationModel.FromOnnx(modelBytes, options))
{
    DnnClassificationResult result = classifier.Classify(image);
    Console.WriteLine($"{result.ClassIndex}: {result.Label} ({result.Score})");
}
```

All preprocessing is explicit and must match the model: positive output width/height, float32 NCHW layout, mean, per-channel scale, channel swap, and resize/crop/letterbox policy. Images must be nonempty two-dimensional CV_8U or CV_32F with the declared 1, 3 or 4 channels. The preview supports a single named input and a selected terminal named output. The runtime must support the supplied graph and batch sizes; `MaximumBatchSize` is a caller limit and does not make a fixed-batch graph dynamic.

`ClassifyBatch` takes an explicit image array. Output must be a single-channel float32 NC matrix whose rows equal the supplied image count and whose columns equal the label count. The wrapper validates the complete output, including every score, before constructing results. Rank/dimension, numeric-type and NaN/infinity failures raise `DnnClassificationOutputException` with an output name and structured reason. Import, unsupported operator, input name and backend errors retain their original exception. A failed inference returns no partial batch.

Scores retain raw model values, including negatives. The highest score selects the zero-based class index; equal scores select the lowest index. No softmax, normalization, probability calibration, thresholds or accuracy claim is implied. Duplicate labels are allowed because the score-column index identifies the class.

The model owns and disposes its private `Net` once. Every call and disposal uses the same lock; concurrent callers execute serially and disposal waits for active inference. There is no async/cancellation API. Callers keep borrowed images alive and unchanged until a call returns. Temporary blobs and output Mats are disposed on success and failure. Results contain copied managed scores and labels, expose copies of arrays, and survive image/model disposal and later inference. Result objects need no disposal.

The requested backend is OpenCV with CPU target. Mini packages omit DNN and fail at their existing missing-entrypoint boundary; callers can still use core operations after that failure. GPU/NPU, quantization, detection, segmentation, arbitrary model accuracy, native inference interruption and stable promotion have separate acceptance gates.

This additive managed preview is available in all 15 package TFMs. It does not bind the separate upstream `cv::dnn::ClassificationModel` handle or claim its constructor, preprocessing or classify overloads as implemented. The parser-backed upstream omission counts remain accurate. See the [model wrapper ADR](dnn-model-wrapper-adr.md) and [fixture provenance](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/tests/OpenCvSharp.Tests/Dnn/Fixtures/classification-flatten.README.md).

Execution and package identities are retained in [classification evidence](https://github.com/guojin-yan/OpenCV-CSharp-API/blob/opencv5.x/packaging/dnn/classification-5.1.0-evidence.json). Each tested platform/framework is listed there; compilation for a TFM is distinct from native execution on that CLR. The 189-byte weight-free Flatten fixture proves preprocessing, explicit batching, output validation and ownership only.
