# Classification preview release checks

The final release closeout explicitly runs `Test-DnnClassification51Evidence.ps1` and `Test-DnnClassification51ReleaseGate.ps1`. Every workflow that runs `Test-ProjectInvariants.ps1` reaches these checks through the existing final closeout guard. The aggregate still declares 173 guards; the classifier checks execute inside that guard.

`RevisionValidation.CurrentDnnClassification51` binds the normalized receipt path, length and SHA256, measured implementation commit, and managed package SHA256. It records preview validation and all fourteen measured limits. Missing or extra fields, string booleans, a different receipt or package, and any promoted limit fail validation. Model bytes, exact native packages, consumers and original test outputs are checked by the evidence verifier.

To validate a saved source checkout, run:

```powershell
pwsh -NoProfile -File scripts/New-ReleaseCandidateFinalCloseout.ps1 -Check
pwsh -NoProfile -File scripts/Test-DnnClassification51Evidence.ps1
pwsh -NoProfile -File scripts/Test-DnnClassification51ReleaseGate.ps1
pwsh -NoProfile -File scripts/Test-ReleaseCandidateFinalCloseout.ps1
```

These checks consume the existing classification candidate and its immutable measurement. They do not rebuild or publish a package. Passing them preserves the CPU ONNX classification preview boundary: detection, segmentation, native Model-handle parity, GPU/quantization, other runtime combinations, stable promotion and final publication require their own acceptance evidence. The nine global release gates remain open.

The [classification guide](dnn-classification-preview.md) describes application usage. The [5.1.0 release notes](../releases/5.1.0.md) retain the exact candidate identity and execution coverage.
