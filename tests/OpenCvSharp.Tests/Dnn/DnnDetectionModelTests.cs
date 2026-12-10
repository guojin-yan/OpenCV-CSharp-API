using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Threading.Tasks;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.Dnn;
using DnnCv2 = JYPPX.OpenCvSharp.Dnn.Cv2;

namespace JYPPX.OpenCvSharp.Tests.Dnn
{
    public sealed class DnnDetectionModelTests
    {
        internal static byte[] ModelBytes() => Convert.FromBase64String(File.ReadAllText(Path.Combine(
            AppContext.BaseDirectory, "Dnn", "Fixtures", "detection-identity.onnx.base64")));
        private static string Hash(byte[] bytes)
        {
            using (SHA256 hash = SHA256.Create())
                return BitConverter.ToString(hash.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant();
        }
        private static DnnDetectionModelOptions Options(int batch = 4, int candidates = 4, int channels = 1,
            float score = 0.5F, float nms = 0.5F, DnnDetectionNmsPolicy policy = DnnDetectionNmsPolicy.ClassAware,
            string input = "input", string output = "detections", string[]? labels = null, Image2BlobParams? prep = null)
            => new DnnDetectionModelOptions(new DnnModelProvenance(Hash(ModelBytes()), "repository synthetic Identity",
                "Apache-2.0", "normalized-xyxy-confidence-class-v1"), input, output,
                prep ?? new Image2BlobParams(new Scalar(1), new Size(6, 4)), channels, candidates,
                labels ?? new[] { "first", "second" }, score, nms, policy, batch);

        private static readonly float[] Pixels = {
            0, 0, 1, 1, 0.9F, 0,
            0, 0, 1, 1, 0.8F, 0,
            0, 0, 1, 1, 0.8F, 1,
            0, 0, 0.5F, 1, 0.5F, 1 };
        private static Mat Image(float[]? values = null)
        { var image = new Mat(4, 6, MatType.CV_32FC1); image.CopyFrom(values ?? Pixels); return image; }

        [Fact]
        public void ExplicitOptionsRejectInvalidContractsWithoutLoadingNative()
        {
            Assert.Throws<ArgumentException>(() => Options(input: "bad\0input"));
            Assert.Throws<ArgumentException>(() => Options(output: " "));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(channels: 2));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(batch: 0));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(batch: int.MaxValue));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(candidates: 0));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(candidates: int.MaxValue));
            Assert.Throws<ArgumentException>(() => Options(labels: Array.Empty<string>()));
            Assert.Throws<ArgumentException>(() => Options(labels: new string[] { null! }));
            Assert.Throws<ArgumentException>(() => Options(labels: new[] { " " }));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(policy: (DnnDetectionNmsPolicy)99));
            foreach (float invalid in new[] { -0.1F, 1.1F, float.NaN, float.PositiveInfinity })
            {
                Assert.Throws<ArgumentOutOfRangeException>(() => Options(score: invalid));
                Assert.Throws<ArgumentOutOfRangeException>(() => Options(nms: invalid));
            }
            var labels = new[] { "a", "b" }; var options = Options(labels: labels);
            labels[0] = "changed"; options.Labels[1] = "changed";
            Assert.Equal(new[] { "a", "b" }, options.Labels);
        }

        [Fact]
        public void PreprocessingMustBeExplicitFiniteFloat32NchwDirectResize()
        {
            foreach (var invalid in new[] { new Image2BlobParams(),
                new Image2BlobParams(new Scalar(1), new Size(6, 4), ddepth: MatType.CV_8U),
                new Image2BlobParams(new Scalar(1), new Size(6, 4), dataLayout: DnnDataLayout.Nhwc),
                new Image2BlobParams(new Scalar(1), new Size(6, 4), paddingMode: DnnImagePaddingMode.CropCenter),
                new Image2BlobParams(new Scalar(1), new Size(6, 4), paddingMode: DnnImagePaddingMode.Letterbox),
                new Image2BlobParams(new Scalar(double.NaN), new Size(6, 4)),
                new Image2BlobParams(new Scalar(1), new Size(6, 4), new Scalar(double.PositiveInfinity)),
                new Image2BlobParams(new Scalar(1), new Size(6, 4), borderValue: new Scalar(double.NegativeInfinity)) })
                Assert.Throws<ArgumentException>(() => Options(prep: invalid));
        }

        [Fact]
        public void ModelHashIsCheckedBeforeNativeLoadAndByteArrayIsBorrowed()
        {
            byte[] bytes = ModelBytes();
            Assert.Equal("87975597041939f9fea5dccc9728c42e40c82d851cefb04607d32eae73d3f235", Hash(bytes));
            bytes[0] ^= 1;
            Assert.Throws<ArgumentException>(() => DnnDetectionModel.FromOnnx(bytes, Options()));
            Assert.Throws<ArgumentNullException>(() => DnnDetectionModel.FromOnnx(null!, Options()));
            Assert.Throws<ArgumentException>(() => DnnDetectionModel.FromOnnx(Array.Empty<byte>(), Options()));
            Assert.Throws<ArgumentNullException>(() => DnnDetectionModel.FromOnnx(ModelBytes(), null!));
        }

        [Theory]
        [InlineData(DnnDetectionNmsPolicy.None, 3)]
        [InlineData(DnnDetectionNmsPolicy.ClassAware, 2)]
        [InlineData(DnnDetectionNmsPolicy.ClassAgnostic, 1)]
        public void NativeNmsUsesDeclaredClassPolicyAndStableScoreOrdering(DnnDetectionNmsPolicy policy, int count)
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnDetectionModel.FromOnnx(ModelBytes(), Options(policy: policy)))
            using (Mat image = Image())
            {
                var detections = model.Detect(image).Detections;
                Assert.Equal(count, detections.Length);
                Assert.Equal(policy == DnnDetectionNmsPolicy.None ? new[] { 0, 1, 2 } :
                    policy == DnnDetectionNmsPolicy.ClassAware ? new[] { 0, 2 } : new[] { 0 }, detections.Select(d => d.SourceIndex));
                Assert.Equal(new Rect2d(0, 0, 6, 4), detections[0].Box);
                Assert.Equal(0.9F, detections[0].Score); Assert.Equal("first", detections[0].Label);
                Assert.Equal(Pixels, image.ToArray<float>());
            }
        }

        [Fact]
        public void ThresholdEqualityAndIouEqualityAreExclusiveAndEmptyIsValid()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            float[] values = (float[])Pixels.Clone(); values[16] = 0.5F; values[22] = 0.8F;
            using (Mat image = Image(values))
            using (var model = DnnDetectionModel.FromOnnx(ModelBytes(), Options(policy: DnnDetectionNmsPolicy.ClassAgnostic)))
            using (var empty = DnnDetectionModel.FromOnnx(ModelBytes(), Options(score: 1)))
            using (var all = DnnDetectionModel.FromOnnx(ModelBytes(), Options(nms: 1, score: 0)))
            {
                Assert.Equal(new[] { 0, 3 }, model.Detect(image).Detections.Select(d => d.SourceIndex));
                Assert.Empty(empty.Detect(image).Detections);
                Assert.Equal(4, all.Detect(image).Detections.Length);
            }
        }

        [Fact]
        public void IouThresholdOneKeepsIdenticalFractionalBoxesAtLargeOriginalDimensions()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            float[] row = { 0.6845783591270447F, 0.7637092471122742F, 0.8585213422775269F, 0.8599662780761719F, 0.9F, 0 };
            using (Mat image = Image(Enumerable.Range(0, 4).SelectMany(_ => row).ToArray()))
            using (Mat output = DnnCv2.BlobFromImage(image))
            {
                // Exercise coordinate arithmetic without allocating an enormous input image.
                var result = DnnDetectionModel.ConvertOutput(output, new[] { new Size(1679737578, 161510526) }, Options(nms: 1))[0];
                Assert.Equal(new[] { 0, 1, 2, 3 }, result.Detections.Select(d => d.SourceIndex));
            }
        }

        [Fact]
        public void BatchOrderCopiedArraysAndResultsSurviveOwners()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            DnnDetectionResult[] saved;
            byte[] bytes = ModelBytes();
            using (var model = DnnDetectionModel.FromOnnx(bytes, Options()))
            using (Mat first = Image())
            using (Mat second = Image(Pixels.Select((v, i) => i == 4 ? 0.6F : v).ToArray()))
            {
                Array.Clear(bytes, 0, bytes.Length);
                saved = model.DetectBatch(new[] { first, second });
                Assert.Equal(new[] { 0, 2 }, saved[0].Detections.Select(d => d.SourceIndex));
                Assert.Equal(new[] { 1, 2 }, saved[1].Detections.Select(d => d.SourceIndex));
                saved[0].Detections[0] = null!;
                foreach (int n in new[] { 4, 1, 2, 1 })
                    Assert.Equal(n, model.DetectBatch(Enumerable.Repeat(first, n).ToArray()).Length);
            }
            Assert.Equal(new Size(6, 4), saved[0].ImageSize);
            Assert.Equal("first", saved[0].Detections[0].Label);
            Assert.Equal(new[] { 0, 2 }, saved[0].Detections.Select(d => d.SourceIndex));
        }

        [Fact]
        public void DirectResizeMapsEachImageToItsOriginalDimensions()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnDetectionModel.FromOnnx(ModelBytes(), Options()))
            using (Mat original = Image())
            using (var large = new Mat())
            {
                JYPPX.OpenCvSharp.ImgProc.Cv2.Resize(original, large, new Size(12, 8), interpolation: JYPPX.OpenCvSharp.ImgProc.InterpolationFlags.Nearest);
                var results = model.DetectBatch(new[] { original, large });
                Assert.Equal(new Size(12, 8), results[1].ImageSize);
                Assert.Equal(new Rect2d(0, 0, 12, 8), results[1].Detections[0].Box);
                Assert.Equal(new Rect2d(0, 0, 6, 4), results[0].Detections[0].Box);
            }
        }

        [Fact]
        public void NoncontinuousBorrowedRoiIsPreserved()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnDetectionModel.FromOnnx(ModelBytes(), Options()))
            using (var owner = new Mat(4, 8, MatType.CV_32FC1, new Scalar(123)))
            using (Mat roi = owner.SubMat(new Rect(1, 0, 6, 4)))
            {
                roi.CopyFrom(Pixels); Assert.False(roi.IsContinuous);
                Assert.Equal(new[] { 0, 2 }, model.Detect(roi).Detections.Select(d => d.SourceIndex));
                Assert.Equal(Pixels, roi.ToArray<float>()); Assert.Equal(123F, owner.ToArray<float>()[0]);
            }
        }

        [Theory]
        [InlineData(18, float.NaN, DnnDetectionOutputError.NonFiniteValue)]
        [InlineData(22, float.PositiveInfinity, DnnDetectionOutputError.NonFiniteValue)]
        [InlineData(23, float.NegativeInfinity, DnnDetectionOutputError.NonFiniteValue)]
        [InlineData(22, -0.1F, DnnDetectionOutputError.ScoreRange)]
        [InlineData(22, 1.1F, DnnDetectionOutputError.ScoreRange)]
        [InlineData(23, 0.5F, DnnDetectionOutputError.ClassId)]
        [InlineData(23, -1F, DnnDetectionOutputError.ClassId)]
        [InlineData(23, 2F, DnnDetectionOutputError.ClassId)]
        [InlineData(18, -0.1F, DnnDetectionOutputError.Box)]
        [InlineData(20, 1.1F, DnnDetectionOutputError.Box)]
        [InlineData(20, 0F, DnnDetectionOutputError.Box)]
        [InlineData(18, 0.75F, DnnDetectionOutputError.Box)]
        public void MalformedFilteredRowInLastImageRejectsWholeBatchAndRecovers(int index, float value, DnnDetectionOutputError reason)
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            float[] values = (float[])Pixels.Clone(); values[index] = value;
            using (var model = DnnDetectionModel.FromOnnx(ModelBytes(), Options()))
            using (Mat good = Image())
            using (Mat bad = Image(values))
            {
                var error = Assert.Throws<DnnDetectionOutputException>(() => model.DetectBatch(new[] { good, bad }));
                Assert.Equal(reason, error.Error); Assert.Equal("detections", error.OutputName);
                Assert.Equal(2, model.Detect(good).Detections.Length); Assert.False(bad.IsDisposed);
            }
        }

        [Fact]
        public void ActualEqualElementDimensionPermutationIsRejected()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            foreach (var size in new[] { new Size(4, 6), new Size(12, 2) })
                using (var image = new Mat(size, MatType.CV_32FC1, new Scalar(0)))
                using (Mat output = DnnCv2.BlobFromImage(image))
                    Assert.Equal(DnnDetectionOutputError.Shape, Assert.Throws<DnnDetectionOutputException>(() =>
                        DnnDetectionModel.ConvertOutput(output, new[] { new Size(6, 4) }, Options())).Error);
            using (var image = new Mat(2, 3, MatType.CV_32FC4, new Scalar(0)))
            using (Mat output = DnnCv2.BlobFromImage(image))
                Assert.Equal(DnnDetectionOutputError.Shape, Assert.Throws<DnnDetectionOutputException>(() =>
                    DnnDetectionModel.ConvertOutput(output, new[] { new Size(6, 4) }, Options())).Error);
        }

        [Fact]
        public void RankAndNumericTypeAreValidated()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (Mat image = Image())
            using (var bytes = new Mat(4, 6, MatType.CV_8UC1, new Scalar(0)))
            using (Mat output = DnnCv2.BlobFromImage(bytes, ddepth: MatType.CV_8U))
            {
                Assert.Equal(DnnDetectionOutputError.Shape, Assert.Throws<DnnDetectionOutputException>(() =>
                    DnnDetectionModel.ConvertOutput(image, new[] { image.Size }, Options())).Error);
                Assert.Equal(DnnDetectionOutputError.NumericType, Assert.Throws<DnnDetectionOutputException>(() =>
                    DnnDetectionModel.ConvertOutput(output, new[] { image.Size }, Options())).Error);
            }
        }

        [Fact]
        public void NamesInputValidationAndDisposalDoNotConsumeBorrowedImages()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            Assert.Throws<ArgumentException>(() => DnnDetectionModel.FromOnnx(ModelBytes(), Options(output: "missing")));
            using (var wrong = DnnDetectionModel.FromOnnx(ModelBytes(), Options(input: "missing")))
            using (var model = DnnDetectionModel.FromOnnx(ModelBytes(), Options(batch: 1)))
            using (Mat image = Image())
            using (var empty = new Mat())
            using (var wrongChannels = new Mat(4, 6, MatType.CV_32FC3))
            using (var wrongDepth = new Mat(4, 6, MatType.CV_64FC1))
            using (Mat blob = DnnCv2.BlobFromImage(image))
            {
                Assert.Throws<OpenCvException>(() => wrong.Detect(image));
                Assert.Throws<ArgumentNullException>(() => model.Detect(null!));
                Assert.Throws<ArgumentNullException>(() => model.DetectBatch(null!));
                Assert.Throws<ArgumentException>(() => model.DetectBatch(Array.Empty<Mat>()));
                Assert.Throws<ArgumentException>(() => model.DetectBatch(new[] { image, image }));
                Assert.Throws<ArgumentException>(() => model.DetectBatch(new Mat[] { null! }));
                foreach (Mat bad in new[] { empty, wrongChannels, wrongDepth, blob })
                    Assert.Throws<ArgumentException>(() => model.Detect(bad));
                Mat dead = Image(); dead.Dispose(); Assert.Throws<ObjectDisposedException>(() => model.Detect(dead));
                Assert.Equal(2, model.Detect(image).Detections.Length);
                model.Dispose(); model.Dispose(); Assert.True(model.IsDisposed);
                Assert.Throws<ObjectDisposedException>(() => model.Detect(image));
                Assert.Equal(Pixels, image.ToArray<float>());
            }
        }

        [Fact]
        public void ConcurrentCallsAreSerializedAndResultsIndependent()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnDetectionModel.FromOnnx(ModelBytes(), Options()))
                Parallel.For(0, 32, i => { using (Mat image = Image())
                { var result = model.Detect(image); result.Detections[0] = null!; Assert.Equal(2, result.Detections.Length); } });
        }
    }
}
