using System;
using System.Security.Cryptography;
using JYPPX.OpenCvSharp.Core;

namespace JYPPX.OpenCvSharp.Dnn
{
    /// <summary>Preview CPU ONNX semantic segmentation composed over an exclusively owned <see cref="Net"/>.</summary>
    /// <remarks>Inference and disposal are serialized. Images are borrowed and must remain alive and unchanged during a call.
    /// This managed composition does not bind cv::dnn::SegmentationModel.</remarks>
    public sealed class DnnSegmentationModel : IDisposable
    {
        private readonly object sync = new object();
        private readonly Net net;
        private bool disposed;

        private DnnSegmentationModel(Net net, DnnSegmentationModelOptions options)
        {
            this.net = net;
            Options = options;
        }

        /// <summary>Gets the immutable provenance, preprocessing, class, mask, and batch contract.</summary>
        public DnnSegmentationModelOptions Options { get; }
        /// <summary>Gets whether the private network has been disposed.</summary>
        public bool IsDisposed { get { lock (sync) return disposed; } }

        /// <summary>Verifies model bytes before loading a private ONNX network with OpenCV backend and CPU target.</summary>
        /// <param name="modelBytes">Borrowed ONNX bytes, copied for hashing and loading; not retained.</param>
        /// <param name="options">Explicit model and semantic segmentation contract.</param>
        /// <returns>A private network owner to dispose after use.</returns>
        /// <exception cref="ArgumentException">The model hash or terminal output name differs from the contract.</exception>
        public static DnnSegmentationModel FromOnnx(byte[] modelBytes, DnnSegmentationModelOptions options)
        {
            if (modelBytes == null) throw new ArgumentNullException(nameof(modelBytes));
            if (modelBytes.Length == 0) throw new ArgumentException("ONNX bytes must not be empty.", nameof(modelBytes));
            if (options == null) throw new ArgumentNullException(nameof(options));
            byte[] copy = (byte[])modelBytes.Clone();
            string hash;
            using (SHA256 hasher = SHA256.Create())
                hash = BitConverter.ToString(hasher.ComputeHash(copy)).Replace("-", string.Empty).ToLowerInvariant();
            if (!string.Equals(hash, options.Provenance.ModelSha256, StringComparison.Ordinal))
                throw new ArgumentException("The ONNX model SHA256 differs from the declared provenance.", nameof(modelBytes));
            Net network = Net.ReadNetFromOnnx(copy);
            try
            {
                bool found = false;
                foreach (string name in network.GetUnconnectedOutLayersNames())
                    if (string.Equals(name, options.OutputName, StringComparison.Ordinal)) found = true;
                if (!found) throw new ArgumentException("The declared terminal output name was not found in the ONNX network.", nameof(options));
                network.SetPreferableBackend(DnnBackend.OpenCV).SetPreferableTarget(DnnTarget.Cpu);
                return new DnnSegmentationModel(network, options);
            }
            catch
            {
                network.Dispose();
                throw;
            }
        }

        /// <summary>Segments one borrowed image using the declared preprocessing and model-output grid.</summary>
        /// <param name="image">Nonempty two-dimensional CV_8U or CV_32F image with the declared channels.</param>
        /// <returns>An independent managed mask, valid after the model and image have been disposed.</returns>
        public DnnSegmentationResult Segment(Mat image)
        {
            if (image == null) throw new ArgumentNullException(nameof(image));
            return SegmentBatch(new[] { image })[0];
        }

        /// <summary>Segments an explicit ordered batch; any invalid score tensor rejects the whole batch.</summary>
        /// <param name="images">Borrowed images, in result order.</param>
        /// <returns>One independent managed mask per supplied image.</returns>
        /// <exception cref="DnnSegmentationOutputException">The output violates its declared shape, numeric type, or finite-score contract.</exception>
        /// <exception cref="ObjectDisposedException">The model or an input image has been disposed.</exception>
        public DnnSegmentationResult[] SegmentBatch(Mat[] images)
        {
            if (images == null) throw new ArgumentNullException(nameof(images));
            Mat[] batch = (Mat[])images.Clone();
            lock (sync)
            {
                if (disposed) throw new ObjectDisposedException(nameof(DnnSegmentationModel));
                if (batch.Length == 0 || batch.Length > Options.MaximumBatchSize)
                    throw new ArgumentException("The image count is outside the declared batch range.", nameof(images));
                foreach (Mat image in batch)
                {
                    if (image == null) throw new ArgumentException("Batch images must not be null.", nameof(images));
                    if (image.IsDisposed) throw new ObjectDisposedException(nameof(images));
                    if (image.Empty || image.Dims != 2 || image.Channels != Options.InputChannels ||
                        (image.Depth != MatType.CV_8U && image.Depth != MatType.CV_32F))
                        throw new ArgumentException("Each image must be nonempty, two-dimensional, CV_8U or CV_32F, with the declared channels.", nameof(images));
                }
                using (Mat blob = Cv2.BlobFromImages(batch, Options.Preprocessing))
                {
                    net.SetInput(blob, Options.InputName);
                    using (Mat output = net.Forward(Options.OutputName))
                        return ConvertOutput(output, batch.Length, Options);
                }
            }
        }

        internal static DnnSegmentationResult[] ConvertOutput(Mat output, int batchSize, DnnSegmentationModelOptions options)
        {
            int pixels = checked(options.OutputSize.Width * options.OutputSize.Height);
            if (output.Dims != 4 || output.Total.ToUInt64() != (ulong)batchSize * (ulong)options.ClassCount * (ulong)pixels)
                throw new DnnSegmentationOutputException(options.OutputName, DnnSegmentationOutputError.Shape);
            if (output.Type != MatType.CV_32FC1)
                throw new DnnSegmentationOutputException(options.OutputName, DnnSegmentationOutputError.NumericType);
            // Unpack the actual tensor. Element count and inferred layer shapes alone
            // cannot distinguish N/C/H/W permutations that have the same total.
            Mat[] scoreImages;
            try { scoreImages = Cv2.ImagesFromBlob(output); }
            catch (OpenCvException error)
            {
                throw new DnnSegmentationOutputException(options.OutputName, DnnSegmentationOutputError.Shape, error);
            }
            try
            {
                if (scoreImages.Length != batchSize)
                    throw new DnnSegmentationOutputException(options.OutputName, DnnSegmentationOutputError.Shape);
                var masks = new int[batchSize][];
                for (int n = 0; n < batchSize; n++)
                {
                    Mat scores = scoreImages[n];
                    if (scores.Dims != 2 || scores.Rows != options.OutputSize.Height ||
                        scores.Cols != options.OutputSize.Width || scores.Channels != options.ClassCount)
                        throw new DnnSegmentationOutputException(options.OutputName, DnnSegmentationOutputError.Shape);
                    byte[] bytes = scores.ToBytes();
                    var values = new float[checked(pixels * options.ClassCount)];
                    Buffer.BlockCopy(bytes, 0, values, 0, bytes.Length);
                    foreach (float value in values)
                        if (float.IsNaN(value) || float.IsInfinity(value))
                            throw new DnnSegmentationOutputException(options.OutputName, DnnSegmentationOutputError.NonFiniteScore);
                    var indices = new int[pixels];
                    for (int p = 0; p < pixels; p++)
                    {
                        int offset = p * options.ClassCount;
                        int best = 0;
                        for (int c = 1; c < options.ClassCount; c++)
                            if (values[offset + c] > values[offset + best]) best = c;
                        indices[p] = best;
                    }
                    masks[n] = indices;
                }
                var results = new DnnSegmentationResult[batchSize];
                for (int n = 0; n < batchSize; n++) results[n] = new DnnSegmentationResult(masks[n], options);
                return results;
            }
            finally
            {
                foreach (Mat scores in scoreImages) scores?.Dispose();
            }
        }

        /// <summary>Disposes the private network once, after any active inference has completed.</summary>
        public void Dispose()
        {
            lock (sync)
            {
                if (disposed) return;
                disposed = true;
                net.Dispose();
            }
        }
    }
}
