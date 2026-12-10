# Classification fixture

`classification-flatten.onnx.base64` is a synthetic, weight-free ONNX opset 13 graph, IR version 7, created in this repository under Apache-2.0. A single Flatten(axis=1) converts float32 NCHW `[batch,1,1,3]` into NC `[batch,3]`. The symbolic batch dimension permits explicit batch tests. It has no external data, training weights, downloads, or converter dependency.

Decoded size: 189 bytes. SHA256: `f045925df15ac196dd352dfc88bdcfc660c1569c642bd2a751f8da464aaf4618`.

Regenerate with `python generate-classification-flatten.py --output classification-flatten.onnx.base64`. The generator writes standard protobuf fields directly. Actual OpenCV 5.1 CPU inference independently checks the fixture's outputs against supplied image values, including negative values, ties, NaN and infinities. This tests the wrapper path and does not measure classification accuracy or arbitrary model compatibility.
