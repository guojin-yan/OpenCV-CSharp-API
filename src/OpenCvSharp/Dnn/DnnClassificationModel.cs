using System;
using System.Security.Cryptography;
using JYPPX.OpenCvSharp.Core;

namespace JYPPX.OpenCvSharp.Dnn
{
    /// <summary>Preview CPU ONNX image classifier composed over an exclusively owned <see cref="Net"/>.</summary>
    /// <remarks>Calls and disposal are serialized. Callers must keep borrowed images alive and unchanged during inference.
    /// Only explicit NCHW float32 preprocessing and NC float32 output are supported. This is not a binding of cv::dnn::ClassificationModel.</remarks>
    public sealed class DnnClassificationModel : IDisposable
    {
        private readonly object sync = new object();
        private readonly Net net;
        private bool disposed;

        private DnnClassificationModel(Net net, DnnClassificationModelOptions options)
        {
            this.net = net;
            Options = options;
        }

        /// <summary>Gets the immutable model, preprocessing, label, and batch contract.</summary>
        public DnnClassificationModelOptions Options { get; }
        /// <summary>Gets whether the exclusively owned network has been disposed.</summary>
        public bool IsDisposed { get { lock (sync) return disposed; } }

        /// <summary>Verifies model bytes and loads a private ONNX network with OpenCV backend and CPU target.</summary>
        /// <param name="modelBytes">Borrowed ONNX bytes, copied for hashing and loading. No bytes are retained afterwards.</param>
        /// <param name="options">Explicit provenance and classification contract.</param>
        /// <returns>An owner of one private network. Dispose it after use.</returns>
        /// <exception cref="ArgumentException">The model hash or terminal output name differs from the contract.</exception>
        public static DnnClassificationModel FromOnnx(byte[] modelBytes, DnnClassificationModelOptions options)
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
                return new DnnClassificationModel(network, options);
            }
            catch
            {
                network.Dispose();
                throw;
            }
        }

        /// <summary>Classifies one borrowed image using the explicit preprocessing contract.</summary>
        /// <param name="image">Nonempty two-dimensional CV_8U or CV_32F image with the declared channels.</param>
        /// <returns>An independently owned managed result, valid after model and image disposal.</returns>
        public DnnClassificationResult Classify(Mat image)
        {
            if (image == null) throw new ArgumentNullException(nameof(image));
            return ClassifyBatch(new[] { image })[0];
        }

        /// <summary>Classifies an explicit ordered batch; a malformed output rejects the entire batch.</summary>
        /// <param name="images">Borrowed images, each satisfying the declared channel/depth contract.</param>
        /// <returns>One independent managed result per image in the supplied order.</returns>
        /// <exception cref="DnnClassificationOutputException">Output rank, dimensions, type, or numeric values violate the contract.</exception>
        /// <exception cref="ObjectDisposedException">The model or a supplied image has been disposed.</exception>
        public DnnClassificationResult[] ClassifyBatch(Mat[] images)
        {
            if (images == null) throw new ArgumentNullException(nameof(images));
            Mat[] batch = (Mat[])images.Clone();
            lock (sync)
            {
                if (disposed) throw new ObjectDisposedException(nameof(DnnClassificationModel));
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

        internal static DnnClassificationResult[] ConvertOutput(Mat output, int batchSize, DnnClassificationModelOptions options)
        {
            if (output.Dims != 2 || output.Rows != batchSize || output.Cols != options.ClassCount)
                throw new DnnClassificationOutputException(options.OutputName, DnnClassificationOutputError.Shape);
            if (output.Type != MatType.CV_32FC1)
                throw new DnnClassificationOutputException(options.OutputName, DnnClassificationOutputError.NumericType);
            // The byte-copy API also supports .NET Framework and honors row stride.
            byte[] bytes = output.ToBytes();
            var values = new float[checked(batchSize * options.ClassCount)];
            Buffer.BlockCopy(bytes, 0, values, 0, bytes.Length);
            foreach (float value in values)
                if (float.IsNaN(value) || float.IsInfinity(value))
                    throw new DnnClassificationOutputException(options.OutputName, DnnClassificationOutputError.NonFiniteScore);
            var results = new DnnClassificationResult[batchSize];
            for (int i = 0; i < results.Length; i++)
            {
                var scores = new float[options.ClassCount];
                Array.Copy(values, i * scores.Length, scores, 0, scores.Length);
                results[i] = new DnnClassificationResult(scores, options);
            }
            return results;
        }

        /// <summary>Disposes the private network once, after any active inference completes.</summary>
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
