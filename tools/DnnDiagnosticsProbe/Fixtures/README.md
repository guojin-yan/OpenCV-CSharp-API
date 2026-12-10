# Synthetic diagnostic fixtures

All files are repository-authored Apache-2.0 fixtures. `generate.py` emits ONNX IR 7,
default-domain opset 13 graphs, except the deliberately newer schema fixture. It uses
no downloaded models or Python dependencies. `manifest.json` pins model bytes and
probe specs; `.onnx.base64` contains the exact binary model.

The executable cases are float32 Identity and scalar/per-channel uint8 Q/DQ. Expected
outputs are independently encoded in the generator as uint8 bytes and little-endian
float32 hashes. Q/DQ checks include integer saturation and exact dequantized values.
Signed, absent-zero and axis fixtures exercise metadata facts. Other fixtures test
invalid parameters, malformed storage, future schema/rank and external-data refusal.
The external location `must-not-read.bin` is a sentinel and is never opened.

Regenerate into an empty directory and compare every output byte:

```text
python generate.py --output DESTINATION
```

No fixture demonstrates arbitrary-model accuracy, device placement or accelerator
support. The custom unsupported operation intentionally triggers a native model
failure while the advertised OpenCV/CPU pair remains available.
