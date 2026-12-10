using System;
using JYPPX.OpenCvSharp.Core;

namespace JYPPX.OpenCvSharp.Dnn
{
    /// <summary>Caller-supplied provenance for an ONNX model and its preprocessing policy.</summary>
    /// <remarks>Source and license are declarations, not a license audit. No model is downloaded.</remarks>
    public sealed class DnnModelProvenance
    {
        /// <summary>Creates immutable provenance. The hash is verified before native model loading.</summary>
        /// <param name="modelSha256">Exactly 64 hexadecimal characters identifying the model bytes.</param>
        /// <param name="source">Model source identity, without credentials.</param>
        /// <param name="license">Caller-declared license identity.</param>
        /// <param name="preprocessingRevision">Revision identifying the explicit preprocessing policy.</param>
        public DnnModelProvenance(string modelSha256, string source, string license, string preprocessingRevision)
        {
            RequireText(modelSha256, nameof(modelSha256));
            if (modelSha256.Length != 64) throw new ArgumentException("A SHA256 hash must contain 64 hexadecimal characters.", nameof(modelSha256));
            foreach (char c in modelSha256)
                if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')))
                    throw new ArgumentException("A SHA256 hash must contain hexadecimal characters.", nameof(modelSha256));
            RequireText(source, nameof(source));
            RequireText(license, nameof(license));
            RequireText(preprocessingRevision, nameof(preprocessingRevision));
            ModelSha256 = modelSha256.ToLowerInvariant();
            Source = source;
            License = license;
            PreprocessingRevision = preprocessingRevision;
        }

        /// <summary>Gets the expected SHA256 of the ONNX model bytes.</summary>
        public string ModelSha256 { get; }
        /// <summary>Gets the caller-declared model source identity.</summary>
        public string Source { get; }
        /// <summary>Gets the caller-declared license identity.</summary>
        public string License { get; }
        /// <summary>Gets the revision of the explicit preprocessing policy.</summary>
        public string PreprocessingRevision { get; }

        internal static void RequireText(string value, string name)
        {
            if (value == null) throw new ArgumentNullException(name);
            if (string.IsNullOrWhiteSpace(value) || value.IndexOf('\0') >= 0)
                throw new ArgumentException("A nonempty value without embedded null characters is required.", name);
        }
    }

    /// <summary>Immutable contract for the preview CPU ONNX classifier: NCHW input and NC float32 scores.</summary>
    public sealed class DnnClassificationModelOptions
    {
        private readonly string[] labels;

        /// <summary>Creates an explicit single-input, single-output classification contract.</summary>
        /// <param name="provenance">Model hash, source, license, and preprocessing revision.</param>
        /// <param name="inputName">Exact named model input.</param>
        /// <param name="outputName">Exact terminal model output.</param>
        /// <param name="preprocessing">Explicit positive spatial size, float32 depth and NCHW layout.</param>
        /// <param name="inputChannels">Accepted image channel count: 1, 3, or 4.</param>
        /// <param name="labels">Labels in zero-based score-column order; duplicate labels are allowed.</param>
        /// <param name="maximumBatchSize">Maximum explicitly supplied image count per inference.</param>
        public DnnClassificationModelOptions(DnnModelProvenance provenance, string inputName, string outputName,
            Image2BlobParams preprocessing, int inputChannels, string[] labels, int maximumBatchSize = 1)
        {
            if (provenance == null) throw new ArgumentNullException(nameof(provenance));
            DnnModelProvenance.RequireText(inputName, nameof(inputName));
            DnnModelProvenance.RequireText(outputName, nameof(outputName));
            if (preprocessing == null) throw new ArgumentNullException(nameof(preprocessing));
            if (preprocessing.Size.Width <= 0 || preprocessing.Size.Height <= 0 ||
                preprocessing.DDepth != MatType.CV_32F || preprocessing.DataLayout != DnnDataLayout.Nchw)
                throw new ArgumentException("Classification requires a positive spatial size, CV_32F, and NCHW layout.", nameof(preprocessing));
            ValidateFinite(preprocessing.ScaleFactor, nameof(preprocessing));
            ValidateFinite(preprocessing.Mean, nameof(preprocessing));
            ValidateFinite(preprocessing.BorderValue, nameof(preprocessing));
            if (inputChannels != 1 && inputChannels != 3 && inputChannels != 4)
                throw new ArgumentOutOfRangeException(nameof(inputChannels));
            if (maximumBatchSize <= 0) throw new ArgumentOutOfRangeException(nameof(maximumBatchSize));
            if (labels == null) throw new ArgumentNullException(nameof(labels));
            if (labels.Length == 0) throw new ArgumentException("At least one class label is required.", nameof(labels));
            if ((long)maximumBatchSize * labels.Length > int.MaxValue)
                throw new ArgumentOutOfRangeException(nameof(maximumBatchSize), "The score count must fit in a managed array.");
            this.labels = (string[])labels.Clone();
            foreach (string label in this.labels)
            {
                if (label == null) throw new ArgumentException("Class labels must not contain null entries.", nameof(labels));
                DnnModelProvenance.RequireText(label, nameof(labels));
            }
            Provenance = provenance;
            InputName = inputName;
            OutputName = outputName;
            Preprocessing = preprocessing;
            InputChannels = inputChannels;
            MaximumBatchSize = maximumBatchSize;
        }

        /// <summary>Gets the immutable model provenance.</summary>
        public DnnModelProvenance Provenance { get; }
        /// <summary>Gets the exact input name.</summary>
        public string InputName { get; }
        /// <summary>Gets the exact terminal output name.</summary>
        public string OutputName { get; }
        /// <summary>Gets the explicit immutable image-to-blob parameters.</summary>
        public Image2BlobParams Preprocessing { get; }
        /// <summary>Gets the required image channel count.</summary>
        public int InputChannels { get; }
        /// <summary>Gets the maximum batch size.</summary>
        public int MaximumBatchSize { get; }
        /// <summary>Gets an independently owned copy of the class labels.</summary>
        public string[] Labels { get { return (string[])labels.Clone(); } }

        internal int ClassCount { get { return labels.Length; } }
        internal string LabelAt(int index) { return labels[index]; }

        private static void ValidateFinite(Scalar value, string name)
        {
            foreach (double item in new[] { value.V0, value.V1, value.V2, value.V3 })
                if (double.IsNaN(item) || double.IsInfinity(item))
                    throw new ArgumentException("Preprocessing values must be finite.", name);
        }
    }

    /// <summary>Independently owned managed classification scores for one image.</summary>
    /// <remarks>Scores are raw model values. No softmax, probability calibration, or threshold is applied.</remarks>
    public sealed class DnnClassificationResult
    {
        private readonly float[] scores;

        internal DnnClassificationResult(float[] scores, DnnClassificationModelOptions options)
        {
            this.scores = scores;
            int best = 0;
            for (int i = 1; i < scores.Length; i++) if (scores[i] > scores[best]) best = i;
            ClassIndex = best;
            Label = options.LabelAt(best);
            Score = scores[best];
        }

        /// <summary>Gets the winning zero-based score column; ties select the lowest index.</summary>
        public int ClassIndex { get; }
        /// <summary>Gets the label corresponding to the winning column.</summary>
        public string Label { get; }
        /// <summary>Gets the winning raw model score.</summary>
        public float Score { get; }
        /// <summary>Gets an independently owned copy of all raw model scores in label order.</summary>
        public float[] Scores { get { return (float[])scores.Clone(); } }
    }

    /// <summary>Reasons a classification output cannot satisfy its declared contract.</summary>
    public enum DnnClassificationOutputError
    {
        /// <summary>The tensor is not a two-dimensional batch-by-class matrix.</summary>
        Shape = 0,
        /// <summary>The tensor is not single-channel float32.</summary>
        NumericType = 1,
        /// <summary>At least one raw score is NaN or infinity.</summary>
        NonFiniteScore = 2
    }

    /// <summary>A model output failed classification validation; no partial batch is returned.</summary>
    public sealed class DnnClassificationOutputException : InvalidOperationException
    {
        internal DnnClassificationOutputException(string outputName, DnnClassificationOutputError error)
            : base("Classification output '" + outputName + "' violates its contract: " + error + ".")
        {
            OutputName = outputName;
            Error = error;
        }

        /// <summary>Gets the rejected output name.</summary>
        public string OutputName { get; }
        /// <summary>Gets the structured validation reason.</summary>
        public DnnClassificationOutputError Error { get; }
    }
}
