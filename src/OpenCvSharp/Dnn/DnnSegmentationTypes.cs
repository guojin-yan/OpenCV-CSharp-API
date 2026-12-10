using System;
using JYPPX.OpenCvSharp.Core;

namespace JYPPX.OpenCvSharp.Dnn
{
    /// <summary>Immutable contract for preview CPU ONNX semantic segmentation with NCHW float32 scores.</summary>
    /// <remarks>Masks stay in the declared model-output grid. Preprocessing directly resizes images;
    /// cropping, padding, automatic mask resizing, and probability calibration are not supported.</remarks>
    public sealed class DnnSegmentationModelOptions
    {
        private readonly string[] labels;

        /// <summary>Creates an explicit single-input, single-output semantic segmentation contract.</summary>
        /// <param name="provenance">Model hash, source, license, and preprocessing revision.</param>
        /// <param name="inputName">Exact model input name.</param>
        /// <param name="outputName">Exact terminal output name.</param>
        /// <param name="preprocessing">Positive size, float32 NCHW preprocessing with direct resizing and no padding.</param>
        /// <param name="inputChannels">Accepted image channel count: 1, 3, or 4.</param>
        /// <param name="outputSize">Exact width and height of the model-output mask, before any application resizing.</param>
        /// <param name="labels">One label per score channel, in zero-based class order; duplicate labels are allowed.</param>
        /// <param name="maximumBatchSize">Maximum explicitly supplied image count per inference.</param>
        public DnnSegmentationModelOptions(DnnModelProvenance provenance, string inputName, string outputName,
            Image2BlobParams preprocessing, int inputChannels, Size outputSize, string[] labels, int maximumBatchSize = 1)
        {
            if (provenance == null) throw new ArgumentNullException(nameof(provenance));
            DnnModelProvenance.RequireText(inputName, nameof(inputName));
            DnnModelProvenance.RequireText(outputName, nameof(outputName));
            if (preprocessing == null) throw new ArgumentNullException(nameof(preprocessing));
            if (preprocessing.Size.Width <= 0 || preprocessing.Size.Height <= 0 ||
                preprocessing.DDepth != MatType.CV_32F || preprocessing.DataLayout != DnnDataLayout.Nchw ||
                preprocessing.PaddingMode != DnnImagePaddingMode.None)
                throw new ArgumentException("Segmentation requires a positive size, CV_32F, NCHW, and direct resizing without cropping or padding.", nameof(preprocessing));
            ValidateFinite(preprocessing.ScaleFactor);
            ValidateFinite(preprocessing.Mean);
            ValidateFinite(preprocessing.BorderValue);
            if (inputChannels != 1 && inputChannels != 3 && inputChannels != 4)
                throw new ArgumentOutOfRangeException(nameof(inputChannels));
            if (outputSize.Width <= 0 || outputSize.Height <= 0)
                throw new ArgumentOutOfRangeException(nameof(outputSize));
            if (maximumBatchSize <= 0) throw new ArgumentOutOfRangeException(nameof(maximumBatchSize));
            if (labels == null) throw new ArgumentNullException(nameof(labels));
            if (labels.Length == 0 || labels.Length > MatType.ChannelMax)
                throw new ArgumentException("The class count must be between 1 and OpenCV's maximum image channel count.", nameof(labels));
            long pixels = (long)outputSize.Width * outputSize.Height;
            if (pixels > int.MaxValue / sizeof(float) / labels.Length / maximumBatchSize)
                throw new ArgumentOutOfRangeException(nameof(outputSize), "The entire batch of float32 scores must fit in a managed byte array.");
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
            OutputSize = outputSize;
            MaximumBatchSize = maximumBatchSize;
        }

        /// <summary>Gets the immutable model provenance.</summary>
        public DnnModelProvenance Provenance { get; }
        /// <summary>Gets the exact model input name.</summary>
        public string InputName { get; }
        /// <summary>Gets the exact terminal output name.</summary>
        public string OutputName { get; }
        /// <summary>Gets the immutable direct-resize image preprocessing parameters.</summary>
        public Image2BlobParams Preprocessing { get; }
        /// <summary>Gets the required image channel count.</summary>
        public int InputChannels { get; }
        /// <summary>Gets the exact model-output mask dimensions.</summary>
        public Size OutputSize { get; }
        /// <summary>Gets the maximum explicitly supplied image count.</summary>
        public int MaximumBatchSize { get; }
        /// <summary>Gets an independent copy of labels in zero-based score-channel order.</summary>
        public string[] Labels { get { return (string[])labels.Clone(); } }

        internal int ClassCount { get { return labels.Length; } }

        private static void ValidateFinite(Scalar value)
        {
            foreach (double item in new[] { value.V0, value.V1, value.V2, value.V3 })
                if (double.IsNaN(item) || double.IsInfinity(item))
                    throw new ArgumentException("Preprocessing values must be finite.", "preprocessing");
        }
    }

    /// <summary>An independent managed class-index mask for one image in the model-output grid.</summary>
    /// <remarks>Each pixel selects its highest raw score; ties select the lowest class index.
    /// No threshold, softmax, interpolation, or inverse image transform is applied.</remarks>
    public sealed class DnnSegmentationResult
    {
        private readonly int[] classIndices;
        private readonly DnnSegmentationModelOptions options;

        internal DnnSegmentationResult(int[] classIndices, DnnSegmentationModelOptions options)
        {
            this.classIndices = classIndices;
            this.options = options;
        }

        /// <summary>Gets the mask width and height in model-output coordinates.</summary>
        public Size MaskSize { get { return options.OutputSize; } }
        /// <summary>Gets an independent row-major copy of zero-based class indices.</summary>
        public int[] ClassIndices { get { return (int[])classIndices.Clone(); } }
        /// <summary>Gets an independent copy of labels indexed by class id.</summary>
        public string[] Labels { get { return options.Labels; } }

        /// <summary>Creates an independent CV_32SC1 mask in model-output coordinates.</summary>
        /// <returns>A new caller-owned matrix; dispose it after use. It does not alias this result or another mask.</returns>
        public Mat CreateClassMask()
        {
            var mask = new Mat(MaskSize, MatType.CV_32SC1);
            try
            {
                var bytes = new byte[checked(classIndices.Length * sizeof(int))];
                Buffer.BlockCopy(classIndices, 0, bytes, 0, bytes.Length);
                mask.CopyFrom(bytes);
                return mask;
            }
            catch
            {
                mask.Dispose();
                throw;
            }
        }
    }

    /// <summary>Reasons a segmentation score tensor cannot satisfy its declared contract.</summary>
    public enum DnnSegmentationOutputError
    {
        /// <summary>Rank, batch, class count, or spatial dimensions differ from the declared NCHW output.</summary>
        Shape = 0,
        /// <summary>The tensor is not single-channel float32.</summary>
        NumericType = 1,
        /// <summary>At least one score, including a losing class, is NaN or infinity.</summary>
        NonFiniteScore = 2
    }

    /// <summary>A segmentation output failed validation; no partial batch is returned.</summary>
    public sealed class DnnSegmentationOutputException : InvalidOperationException
    {
        internal DnnSegmentationOutputException(string outputName, DnnSegmentationOutputError error, Exception? inner = null)
            : base("Segmentation output '" + outputName + "' violates its contract: " + error + ".", inner)
        {
            OutputName = outputName;
            Error = error;
        }

        /// <summary>Gets the rejected terminal output name.</summary>
        public string OutputName { get; }
        /// <summary>Gets the structured validation reason.</summary>
        public DnnSegmentationOutputError Error { get; }
    }
}
