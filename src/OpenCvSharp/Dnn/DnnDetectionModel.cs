using System;
using System.Collections.Generic;
using System.Security.Cryptography;
using JYPPX.OpenCvSharp.Core;

namespace JYPPX.OpenCvSharp.Dnn
{
    /// <summary>Preview CPU ONNX detection composed over a private, exclusively owned <see cref="Net"/>.</summary>
    /// <remarks>Inference and disposal are serialized. Input Mats are borrowed and must remain alive and
    /// unchanged throughout a call. This does not bind cv::dnn::DetectionModel.</remarks>
    public sealed class DnnDetectionModel : IDisposable
    {
        private readonly object sync = new object();
        private readonly Net net;
        private bool disposed;
        private DnnDetectionModel(Net net, DnnDetectionModelOptions options) { this.net = net; Options = options; }
        /// <summary>Gets the immutable model, preprocessing, output, threshold, and suppression contract.</summary>
        public DnnDetectionModelOptions Options { get; }
        /// <summary>Gets whether the private network has been disposed.</summary>
        public bool IsDisposed { get { lock (sync) return disposed; } }

        /// <summary>Copies and verifies ONNX bytes before loading an OpenCV-backend CPU network.</summary>
        /// <param name="modelBytes">Borrowed model bytes, copied for hashing and loading, not retained.</param>
        /// <param name="options">Explicit detection contract and provenance.</param>
        /// <returns>A network owner to dispose after use.</returns>
        public static DnnDetectionModel FromOnnx(byte[] modelBytes, DnnDetectionModelOptions options)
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
                return new DnnDetectionModel(network, options);
            }
            catch { network.Dispose(); throw; }
        }

        /// <summary>Detects in one borrowed image, mapping normalized boxes to its original dimensions.</summary>
        public DnnDetectionResult Detect(Mat image)
        {
            if (image == null) throw new ArgumentNullException(nameof(image));
            return DetectBatch(new[] { image })[0];
        }

        /// <summary>Detects in an explicit ordered batch; any malformed output rejects the whole batch.</summary>
        /// <param name="images">Nonempty borrowed two-dimensional CV_8U or CV_32F images with the declared channels.</param>
        /// <returns>Independent managed results in input order, valid after the model and inputs are disposed.</returns>
        /// <exception cref="DnnDetectionOutputException">The complete output violates its shape or row contract.</exception>
        public DnnDetectionResult[] DetectBatch(Mat[] images)
        {
            if (images == null) throw new ArgumentNullException(nameof(images));
            Mat[] batch = (Mat[])images.Clone();
            lock (sync)
            {
                if (disposed) throw new ObjectDisposedException(nameof(DnnDetectionModel));
                if (batch.Length == 0 || batch.Length > Options.MaximumBatchSize)
                    throw new ArgumentException("The image count is outside the declared batch range.", nameof(images));
                var sizes = new Size[batch.Length];
                for (int i = 0; i < batch.Length; i++)
                {
                    Mat image = batch[i];
                    if (image == null) throw new ArgumentException("Batch images must not be null.", nameof(images));
                    if (image.IsDisposed) throw new ObjectDisposedException(nameof(images));
                    if (image.Empty || image.Dims != 2 || image.Channels != Options.InputChannels ||
                        (image.Depth != MatType.CV_8U && image.Depth != MatType.CV_32F))
                        throw new ArgumentException("Images must be nonempty, two-dimensional, CV_8U or CV_32F, with the declared channels.", nameof(images));
                    sizes[i] = image.Size;
                }
                using (Mat blob = Cv2.BlobFromImages(batch, Options.Preprocessing))
                {
                    net.SetInput(blob, Options.InputName);
                    using (Mat output = net.Forward(Options.OutputName)) return ConvertOutput(output, sizes, Options);
                }
            }
        }

        internal static DnnDetectionResult[] ConvertOutput(Mat output, Size[] sizes, DnnDetectionModelOptions options)
        {
            if (output.Dims != 4 || output.Total.ToUInt64() != (ulong)sizes.Length * (ulong)options.CandidateCount * 6)
                throw new DnnDetectionOutputException(options.OutputName, DnnDetectionOutputError.Shape);
            if (output.Type != MatType.CV_32FC1)
                throw new DnnDetectionOutputException(options.OutputName, DnnDetectionOutputError.NumericType);
            Mat[] rows;
            try { rows = Cv2.ImagesFromBlob(output); }
            catch (OpenCvException error)
            { throw new DnnDetectionOutputException(options.OutputName, DnnDetectionOutputError.Shape, error); }
            try
            {
                if (rows.Length != sizes.Length)
                    throw new DnnDetectionOutputException(options.OutputName, DnnDetectionOutputError.Shape);
                var results = new DnnDetectionResult[sizes.Length];
                for (int n = 0; n < rows.Length; n++)
                {
                    Mat image = rows[n];
                    if (image.Dims != 2 || image.Channels != 1 || image.Rows != options.CandidateCount || image.Cols != 6)
                        throw new DnnDetectionOutputException(options.OutputName, DnnDetectionOutputError.Shape);
                    byte[] bytes = image.ToBytes();
                    var values = new float[checked(options.CandidateCount * 6)];
                    Buffer.BlockCopy(bytes, 0, values, 0, bytes.Length);
                    var candidates = new List<DnnDetection>();
                    for (int i = 0; i < options.CandidateCount; i++)
                    {
                        int k = i * 6;
                        for (int f = 0; f < 6; f++)
                            if (float.IsNaN(values[k + f]) || float.IsInfinity(values[k + f]))
                                throw new DnnDetectionOutputException(options.OutputName, DnnDetectionOutputError.NonFiniteValue);
                        float x1 = values[k], y1 = values[k + 1], x2 = values[k + 2], y2 = values[k + 3];
                        float score = values[k + 4], id = values[k + 5];
                        if (!DnnDetectionModelOptions.UnitInterval(score))
                            throw new DnnDetectionOutputException(options.OutputName, DnnDetectionOutputError.ScoreRange);
                        if (id < 0 || id >= options.ClassCount || id != Math.Floor(id))
                            throw new DnnDetectionOutputException(options.OutputName, DnnDetectionOutputError.ClassId);
                        if (!DnnDetectionModelOptions.UnitInterval(x1) || !DnnDetectionModelOptions.UnitInterval(y1) ||
                            !DnnDetectionModelOptions.UnitInterval(x2) || !DnnDetectionModelOptions.UnitInterval(y2) || x2 <= x1 || y2 <= y1)
                            throw new DnnDetectionOutputException(options.OutputName, DnnDetectionOutputError.Box);
                        if (score > options.ScoreThreshold)
                            candidates.Add(new DnnDetection(i, (int)id, options.Label((int)id), score,
                                new Rect2d((double)x1 * sizes[n].Width, (double)y1 * sizes[n].Height,
                                    ((double)x2 - x1) * sizes[n].Width, ((double)y2 - y1) * sizes[n].Height)));
                    }
                    candidates.Sort((a, b) => { int order = b.Score.CompareTo(a.Score); return order != 0 ? order : a.SourceIndex.CompareTo(b.SourceIndex); });
                    var kept = new List<DnnDetection>();
                    foreach (DnnDetection candidate in candidates)
                    {
                        bool suppress = false;
                        if (options.NmsPolicy != DnnDetectionNmsPolicy.None)
                            foreach (DnnDetection previous in kept)
                                if ((options.NmsPolicy == DnnDetectionNmsPolicy.ClassAgnostic || previous.ClassId == candidate.ClassId) &&
                                    IoU(previous.Box, candidate.Box) > options.NmsThreshold) { suppress = true; break; }
                        if (!suppress) kept.Add(candidate);
                    }
                    results[n] = new DnnDetectionResult(sizes[n], kept.ToArray());
                }
                return results;
            }
            finally { foreach (Mat image in rows) image?.Dispose(); }
        }

        private static double IoU(Rect2d a, Rect2d b)
        {
            double width = Math.Max(0, Math.Min(a.X + a.Width, b.X + b.Width) - Math.Max(a.X, b.X));
            double height = Math.Max(0, Math.Min(a.Y + a.Height, b.Y + b.Height) - Math.Max(a.Y, b.Y));
            double intersection = width * height;
            // Reconstructing far image edges can round an identical box's
            // intersection slightly above its area. IoU is always in [0,1].
            return Math.Min(1.0, intersection / (a.Width * a.Height + b.Width * b.Height - intersection));
        }

        /// <summary>Disposes the private network once, after any active inference completes.</summary>
        public void Dispose()
        {
            lock (sync) { if (disposed) return; disposed = true; net.Dispose(); }
        }
    }
}
