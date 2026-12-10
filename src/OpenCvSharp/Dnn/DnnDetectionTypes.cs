using System;
using JYPPX.OpenCvSharp.Core;

namespace JYPPX.OpenCvSharp.Dnn
{
    /// <summary>Preview hard non-maximum suppression policy, applied independently per image.</summary>
    public enum DnnDetectionNmsPolicy
    {
        /// <summary>Keep every candidate above the score threshold, in descending score order.</summary>
        None = 0,
        /// <summary>Suppress overlapping lower-ranked candidates only within the same class.</summary>
        ClassAware = 1,
        /// <summary>Suppress overlapping lower-ranked candidates across all classes.</summary>
        ClassAgnostic = 2
    }

    /// <summary>Immutable CPU ONNX detection contract for float32 [N,1,K,6] output.</summary>
    /// <remarks>Every row is normalized [x1,y1,x2,y2,score,classId]. Direct resizing is required;
    /// boxes map to the original image without clipping or rounding. YOLO/SSD schemas are not inferred.</remarks>
    public sealed class DnnDetectionModelOptions
    {
        private readonly string[] labels;

        /// <summary>Declares all preprocessing, row validation, threshold, and suppression behavior.</summary>
        /// <param name="provenance">Verified model hash, source, license, and preprocessing revision.</param>
        /// <param name="inputName">Exact model input name.</param>
        /// <param name="outputName">Exact terminal output name.</param>
        /// <param name="preprocessing">Positive size, float32 NCHW, direct resizing without cropping or padding.</param>
        /// <param name="inputChannels">Accepted image channels: 1, 3, or 4.</param>
        /// <param name="candidateCount">Exact K rows per image, including rows below the threshold.</param>
        /// <param name="labels">Labels in zero-based class order; copied on entry and access.</param>
        /// <param name="scoreThreshold">Keep scores strictly greater than this value in [0,1].</param>
        /// <param name="nmsThreshold">Suppress when IoU is strictly greater than this value in [0,1].</param>
        /// <param name="nmsPolicy">Explicit suppression policy; ties always prefer the lower source row index.</param>
        /// <param name="maximumBatchSize">Maximum explicitly supplied ordered batch size.</param>
        public DnnDetectionModelOptions(DnnModelProvenance provenance, string inputName, string outputName,
            Image2BlobParams preprocessing, int inputChannels, int candidateCount, string[] labels,
            float scoreThreshold, float nmsThreshold, DnnDetectionNmsPolicy nmsPolicy, int maximumBatchSize = 1)
        {
            if (provenance == null) throw new ArgumentNullException(nameof(provenance));
            DnnModelProvenance.RequireText(inputName, nameof(inputName));
            DnnModelProvenance.RequireText(outputName, nameof(outputName));
            if (preprocessing == null) throw new ArgumentNullException(nameof(preprocessing));
            if (preprocessing.Size.Width <= 0 || preprocessing.Size.Height <= 0 ||
                preprocessing.DDepth != MatType.CV_32F || preprocessing.DataLayout != DnnDataLayout.Nchw ||
                preprocessing.PaddingMode != DnnImagePaddingMode.None)
                throw new ArgumentException("Detection requires positive size, CV_32F, NCHW, and direct resizing without cropping or padding.", nameof(preprocessing));
            ValidateFinite(preprocessing.ScaleFactor);
            ValidateFinite(preprocessing.Mean);
            ValidateFinite(preprocessing.BorderValue);
            if (inputChannels != 1 && inputChannels != 3 && inputChannels != 4)
                throw new ArgumentOutOfRangeException(nameof(inputChannels));
            if (maximumBatchSize <= 0) throw new ArgumentOutOfRangeException(nameof(maximumBatchSize));
            if (candidateCount <= 0 || candidateCount > int.MaxValue / sizeof(float) / 6 / maximumBatchSize)
                throw new ArgumentOutOfRangeException(nameof(candidateCount), "The entire output batch must fit in a managed byte array.");
            if (labels == null) throw new ArgumentNullException(nameof(labels));
            if (labels.Length == 0 || labels.Length > 16777216)
                throw new ArgumentException("At least one class is required; class ids must be exactly representable as float32 integers.", nameof(labels));
            this.labels = (string[])labels.Clone();
            foreach (string label in this.labels)
            {
                if (label == null) throw new ArgumentException("Labels must not contain null entries.", nameof(labels));
                DnnModelProvenance.RequireText(label, nameof(labels));
            }
            if (!UnitInterval(scoreThreshold)) throw new ArgumentOutOfRangeException(nameof(scoreThreshold));
            if (!UnitInterval(nmsThreshold)) throw new ArgumentOutOfRangeException(nameof(nmsThreshold));
            if (nmsPolicy != DnnDetectionNmsPolicy.None && nmsPolicy != DnnDetectionNmsPolicy.ClassAware &&
                nmsPolicy != DnnDetectionNmsPolicy.ClassAgnostic) throw new ArgumentOutOfRangeException(nameof(nmsPolicy));
            Provenance = provenance; InputName = inputName; OutputName = outputName;
            Preprocessing = preprocessing; InputChannels = inputChannels; CandidateCount = candidateCount;
            ScoreThreshold = scoreThreshold; NmsThreshold = nmsThreshold; NmsPolicy = nmsPolicy;
            MaximumBatchSize = maximumBatchSize;
        }

        /// <summary>Gets immutable model provenance.</summary>
        public DnnModelProvenance Provenance { get; }
        /// <summary>Gets the exact input name.</summary>
        public string InputName { get; }
        /// <summary>Gets the exact terminal output name.</summary>
        public string OutputName { get; }
        /// <summary>Gets immutable direct-resize preprocessing parameters.</summary>
        public Image2BlobParams Preprocessing { get; }
        /// <summary>Gets accepted image channels.</summary>
        public int InputChannels { get; }
        /// <summary>Gets the exact output row count per image.</summary>
        public int CandidateCount { get; }
        /// <summary>Gets the exclusive score threshold.</summary>
        public float ScoreThreshold { get; }
        /// <summary>Gets the exclusive IoU threshold.</summary>
        public float NmsThreshold { get; }
        /// <summary>Gets the explicit suppression policy.</summary>
        public DnnDetectionNmsPolicy NmsPolicy { get; }
        /// <summary>Gets the maximum explicit batch size.</summary>
        public int MaximumBatchSize { get; }
        /// <summary>Gets an independent copy of labels indexed by class id.</summary>
        public string[] Labels { get { return (string[])labels.Clone(); } }
        internal int ClassCount { get { return labels.Length; } }
        internal string Label(int index) { return labels[index]; }
        internal static bool UnitInterval(float value) { return value >= 0 && value <= 1; }
        private static void ValidateFinite(Scalar value)
        {
            foreach (double item in new[] { value.V0, value.V1, value.V2, value.V3 })
                if (double.IsNaN(item) || double.IsInfinity(item))
                    throw new ArgumentException("Preprocessing values must be finite.", "preprocessing");
        }
    }

    /// <summary>An immutable detection with a double-precision box in original-image pixel coordinates.</summary>
    public sealed class DnnDetection
    {
        internal DnnDetection(int sourceIndex, int classId, string label, float score, Rect2d box)
        { SourceIndex = sourceIndex; ClassId = classId; Label = label; Score = score; Box = box; }
        /// <summary>Gets the zero-based output row index before filtering or suppression.</summary>
        public int SourceIndex { get; }
        /// <summary>Gets the zero-based class id.</summary>
        public int ClassId { get; }
        /// <summary>Gets the declared class label.</summary>
        public string Label { get; }
        /// <summary>Gets the unmodified model confidence in [0,1].</summary>
        public float Score { get; }
        /// <summary>Gets the original-image box; no clipping or integer rounding is applied.</summary>
        public Rect2d Box { get; }
    }

    /// <summary>Independent managed detections for one image, sorted by score descending then source index ascending.</summary>
    public sealed class DnnDetectionResult
    {
        private readonly DnnDetection[] detections;
        internal DnnDetectionResult(Size imageSize, DnnDetection[] detections)
        { ImageSize = imageSize; this.detections = detections; }
        /// <summary>Gets the original image dimensions used to map normalized boxes.</summary>
        public Size ImageSize { get; }
        /// <summary>Gets an independent array of immutable detections, valid after model and inputs are disposed.</summary>
        public DnnDetection[] Detections { get { return (DnnDetection[])detections.Clone(); } }
    }

    /// <summary>Reasons the complete detection output is rejected, including rows below the score threshold.</summary>
    public enum DnnDetectionOutputError
    {
        /// <summary>Actual output dimensions differ from [N,1,K,6].</summary>
        Shape = 0,
        /// <summary>The output is not single-channel float32.</summary>
        NumericType = 1,
        /// <summary>At least one row field is NaN or infinity.</summary>
        NonFiniteValue = 2,
        /// <summary>A score is outside [0,1].</summary>
        ScoreRange = 3,
        /// <summary>A class id is fractional or outside the declared zero-based class range.</summary>
        ClassId = 4,
        /// <summary>Box coordinates are outside [0,1], reversed, or have zero area.</summary>
        Box = 5
    }

    /// <summary>A detection output failed validation; no partial batch is returned.</summary>
    public sealed class DnnDetectionOutputException : InvalidOperationException
    {
        internal DnnDetectionOutputException(string outputName, DnnDetectionOutputError error, Exception? inner = null)
            : base("Detection output '" + outputName + "' violates its contract: " + error + ".", inner)
        { OutputName = outputName; Error = error; }
        /// <summary>Gets the rejected terminal output name.</summary>
        public string OutputName { get; }
        /// <summary>Gets the structured validation reason.</summary>
        public DnnDetectionOutputError Error { get; }
    }
}
