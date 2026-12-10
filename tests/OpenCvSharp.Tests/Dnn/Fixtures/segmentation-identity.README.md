# Segmentation fixture

`segmentation-identity.onnx.base64` is a synthetic, weight-free Apache-2.0 ONNX opset 13 graph (IR 7), created in this repository. Identity preserves float32 NCHW `[batch,3,2,3]`; the symbolic batch dimension permits changing explicit batch sizes. The 185 decoded bytes have SHA256 `96522c777a9ff971e51d85bd8bf17a8494ce153fabe7c86712ff493527162d7c`.

Regenerate with `python generate-segmentation-identity.py --output segmentation-identity.onnx.base64`. No converter, training weights, external data, or downloads are needed. This fixture verifies preprocessing, actual tensor-shape validation, per-pixel argmax, batching and ownership; it supplies no segmentation accuracy evidence.
