# Detection Identity fixture

Weight-free Apache-2.0 synthetic ONNX opset 13 Identity. Input `input` and terminal
output `detections` are float32 `[batch,1,4,6]`, with dynamic batch. A single-channel
4-by-6 image supplies four normalized `[x1,y1,x2,y2,score,classId]` rows after
explicit blob preprocessing. This tests wrapper semantics, not model accuracy.

Regenerate using `generate-detection-identity.py --output detection-identity.onnx.base64`.
The 190 model bytes have SHA256
`87975597041939f9fea5dccc9728c42e40c82d851cefb04607d32eae73d3f235`.
