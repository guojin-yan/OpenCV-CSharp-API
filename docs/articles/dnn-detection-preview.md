# CPU ONNX detection preview

`DnnDetectionModel` composes an exclusively owned `Net` on the OpenCV backend and
CPU target. It is an additive managed preview, available on all fifteen packaged
TFMs. It does not bind the upstream `DetectionModel` handle or infer YOLO/SSD formats.

Supply `DnnModelProvenance` with the SHA256 of the exact ONNX bytes, source, license,
and preprocessing revision. `FromOnnx` copies and hashes the bytes before native
loading and validates the exact terminal output name. No model is downloaded.

`DnnDetectionModelOptions` declares names, input channels (1/3/4), positive input
size, explicit float32 NCHW preprocessing, exact candidate count K, ordered labels,
maximum batch size, score threshold, IoU threshold, and NMS policy. Only direct
resizing is accepted. Cropping, letterboxing, and implicit format selection are
excluded. Scale, mean, channel swapping and resizing happen exactly as declared.

The only accepted output is single-channel float32 **[N,1,K,6]**. Each row is
`[x1,y1,x2,y2,score,classId]`: finite normalized coordinates in [0,1], positive
area (`x2>x1`, `y2>y1`), finite score in [0,1], and an integer zero-based class id
within the label range. Actual N/C/H/W are unpacked and checked; equal element
counts do not establish a valid shape. All rows, including those below the score
threshold, must satisfy the contract. There are no sentinel/padding rows.
Malformed data throws `DnnDetectionOutputException` with a structured reason;
the complete batch is rejected. Native model/import/input failures retain their
existing exception types. A successful empty result means all valid rows were
filtered, and does not disguise malformed data.

Candidates with `score > ScoreThreshold` are ordered by score descending, then
source row index ascending. Explicit NMS choices are `None`, `ClassAware`, and
`ClassAgnostic`. Hard NMS suppresses a lower-ranked candidate when its IoU with
an already kept applicable candidate is **strictly greater** than `NmsThreshold`.
IoU is bounded by 1 even when reconstructing large image coordinates introduces
rounding. The implementation uses double-precision boxes and IoU, without adaptive decay,
top-K truncation, or score calibration. NMS has quadratic worst-case cost in K.

Normalized x coordinates multiply the original image width; y coordinates
multiply its height. `Box` is a `Rect2d` in original-image pixel coordinates,
without clipping or rounding; a full image box spans [0,width] × [0,height].
This mapping is valid for the declared direct resize. Each detection retains
its raw score, class id, label, and original output row index.

`DetectBatch` borrows explicit ordered input Mats. Keep them alive and unchanged
throughout the call. Results and their copied arrays are independent managed
objects that remain valid after model/input disposal. Inference and disposal
are serialized. All temporary native blob, forward output, and unpacked images
are disposed on success and failure. Dispose the model after use. Concurrent
mutation or disposal of borrowed inputs is outside the contract.

The synthetic 190-byte dynamic-batch Identity fixture proves output validation,
ordering, suppression, ownership, and coordinate mapping. It does not establish
accuracy for real detection models. GPU/NPU, quantization, arbitrary model
formats, other RIDs, and stable promotion require separate evidence. The existing
Full/Mini native runtime packages are reused without rebuilding native code.

See [wrapper ADR](dnn-model-wrapper-adr.md) and the measured record at
`packaging/dnn/detection-5.1.0-evidence.json`. Formal release gates remain open.
