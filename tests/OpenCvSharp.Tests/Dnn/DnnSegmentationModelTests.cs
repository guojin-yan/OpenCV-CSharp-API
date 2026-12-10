using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Threading.Tasks;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.Dnn;

namespace JYPPX.OpenCvSharp.Tests.Dnn
{
    public sealed class DnnSegmentationModelTests
    {
        internal static byte[] ModelBytes() => Convert.FromBase64String(File.ReadAllText(Path.Combine(
            AppContext.BaseDirectory, "Dnn", "Fixtures", "segmentation-identity.onnx.base64")));

        private static string Hash(byte[] bytes)
        {
            using (SHA256 hash = SHA256.Create())
                return BitConverter.ToString(hash.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant();
        }

        private static DnnSegmentationModelOptions Options(int batch = 4, string input = "input", string output = "scores",
            int channels = 3, Size? size = null, string[]? labels = null, Image2BlobParams? preprocessing = null, byte[]? bytes = null)
            => new DnnSegmentationModelOptions(new DnnModelProvenance(Hash(bytes ?? ModelBytes()),
                "repository synthetic Identity fixture", "Apache-2.0", "float32-3x2x3-v1"), input, output,
                preprocessing ?? new Image2BlobParams(new Scalar(1), new Size(3, 2)), channels, size ?? new Size(3, 2),
                labels ?? new[] { "blue", "green", "red" }, batch);

        private static readonly float[] Pixels = { 9, 1, 0, 0, 9, 1, 0, 1, 9, -2, -2, -3, 1, 4, 4, 7, 7, 7 };
        private static readonly int[] Expected = { 0, 1, 2, 0, 1, 0 };

        private static Mat Image(float[]? values = null)
        {
            var result = new Mat(2, 3, MatType.CV_32FC3);
            result.CopyFrom(values ?? Pixels);
            return result;
        }

        [Fact]
        public void OptionsRejectInvalidNamesSizesChannelsCountsAndOverflowWithoutNativeRuntime()
        {
            Assert.Throws<ArgumentException>(() => Options(input: "bad\0input"));
            Assert.Throws<ArgumentException>(() => Options(output: " "));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(channels: 2));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(batch: 0));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(batch: int.MaxValue));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(size: new Size(0, 2)));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(size: new Size(int.MaxValue, int.MaxValue)));
            Assert.Throws<ArgumentException>(() => Options(labels: Array.Empty<string>()));
            Assert.Throws<ArgumentException>(() => Options(labels: Enumerable.Repeat("x", MatType.ChannelMax + 1).ToArray()));
            Assert.Throws<ArgumentException>(() => Options(labels: new[] { "valid", null! }));
            Assert.Throws<ArgumentException>(() => Options(labels: new[] { " " }));
            Assert.Throws<ArgumentNullException>(() => new DnnSegmentationModelOptions(null!, "input", "scores",
                new Image2BlobParams(), 3, new Size(3, 2), new[] { "x" }));
        }

        [Theory]
        [InlineData(DnnImagePaddingMode.CropCenter)]
        [InlineData(DnnImagePaddingMode.Letterbox)]
        public void CropAndPaddingAreExplicitlyUnsupported(DnnImagePaddingMode mode)
        {
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams(new Scalar(1),
                new Size(3, 2), paddingMode: mode)));
        }

        [Fact]
        public void InvalidPreprocessingIsRejectedWithoutNativeRuntime()
        {
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams()));
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams(new Scalar(1), new Size(3, 2), ddepth: MatType.CV_8U)));
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams(new Scalar(1), new Size(3, 2), dataLayout: DnnDataLayout.Nhwc)));
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams(new Scalar(double.NaN), new Size(3, 2))));
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams(new Scalar(1), new Size(3, 2), new Scalar(double.PositiveInfinity))));
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams(new Scalar(1), new Size(3, 2), borderValue: new Scalar(double.NegativeInfinity))));
        }

        [Fact]
        public void LabelsAreCopiedAndHashIsCheckedBeforeNativeLoad()
        {
            string[] labels = { "a", "b", "c" };
            var options = Options(labels: labels);
            labels[0] = "changed"; options.Labels[1] = "changed";
            Assert.Equal(new[] { "a", "b", "c" }, options.Labels);
            byte[] bytes = ModelBytes();
            Assert.Equal("96522c777a9ff971e51d85bd8bf17a8494ce153fabe7c86712ff493527162d7c", Hash(bytes));
            bytes[0] ^= 1;
            Assert.Throws<ArgumentException>(() => DnnSegmentationModel.FromOnnx(bytes, options));
            Assert.Throws<ArgumentNullException>(() => DnnSegmentationModel.FromOnnx(null!, options));
            Assert.Throws<ArgumentException>(() => DnnSegmentationModel.FromOnnx(Array.Empty<byte>(), options));
            Assert.Throws<ArgumentNullException>(() => DnnSegmentationModel.FromOnnx(ModelBytes(), null!));
        }

        [Fact]
        public void NativeBatchMasksSurviveOwnersAndEveryReturnedMaskIsIndependent()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            DnnSegmentationResult[] saved;
            byte[] modelBytes = ModelBytes();
            using (var model = DnnSegmentationModel.FromOnnx(modelBytes, Options()))
            using (Mat first = Image())
            using (Mat second = Image(Pixels.AsEnumerable().Reverse().ToArray()))
            {
                Array.Clear(modelBytes, 0, modelBytes.Length);
                saved = model.SegmentBatch(new[] { first, second });
                Assert.Equal(Expected, saved[0].ClassIndices);
                Assert.Equal(new[] { 0, 0, 1, 0, 1, 2 }, saved[1].ClassIndices);
                Assert.Equal(Pixels, first.ToArray<float>());
                saved[0].ClassIndices[0] = 999; saved[0].Labels[0] = "changed";
                Assert.Equal(Expected, model.Segment(first).ClassIndices);
            }
            Assert.Equal(new Size(3, 2), saved[0].MaskSize);
            Assert.Equal(Expected, saved[0].ClassIndices);
            Assert.Equal(new[] { "blue", "green", "red" }, saved[0].Labels);
            using (Mat mask = saved[0].CreateClassMask())
            using (Mat independent = saved[0].CreateClassMask())
            {
                Assert.Equal(MatType.CV_32SC1, mask.Type);
                Assert.Equal(new Size(3, 2), mask.Size);
                Assert.Equal(Expected, mask.ToArray<int>());
                mask.SetTo(new Scalar(123));
                Assert.Equal(Expected, independent.ToArray<int>());
                Assert.Equal(Expected, saved[0].ClassIndices);
            }
        }

        [Fact]
        public void ByteInputsAndChangingBatchSizesPreserveOrder()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnSegmentationModel.FromOnnx(ModelBytes(), Options()))
            using (var image = new Mat(2, 3, MatType.CV_8UC3))
            {
                byte[] pixels = { 9, 1, 0, 0, 9, 1, 0, 1, 9, 1, 1, 0, 1, 4, 4, 7, 7, 7 };
                image.CopyFrom(pixels);
                foreach (int n in new[] { 1, 4, 2, 1 })
                {
                    var results = model.SegmentBatch(Enumerable.Repeat(image, n).ToArray());
                    Assert.Equal(n, results.Length);
                    Assert.All(results, r => Assert.Equal(Expected, r.ClassIndices));
                }
                Assert.Equal(pixels, image.ToArray<byte>());
            }
        }

        [Fact]
        public void SwappingMeanAndScaleFollowTheDeclaredPolicy()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            var preprocessing = new Image2BlobParams(new Scalar(2), new Size(3, 2), new Scalar(1), swapRB: true);
            using (var model = DnnSegmentationModel.FromOnnx(ModelBytes(), Options(preprocessing: preprocessing)))
            using (Mat image = Image())
                Assert.Equal(new[] { 2, 1, 0, 1, 0, 0 }, model.Segment(image).ClassIndices);
        }

        [Fact]
        public void DirectResizeKeepsMaskInModelCoordinates()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnSegmentationModel.FromOnnx(ModelBytes(), Options()))
            using (var image = new Mat(4, 9, MatType.CV_8UC3, new Scalar(1, 2, 9)))
            {
                var result = model.Segment(image);
                Assert.Equal(new Size(3, 2), result.MaskSize);
                Assert.Equal(Enumerable.Repeat(2, 6), result.ClassIndices);
                Assert.Equal(new Size(9, 4), image.Size);
            }
        }

        [Fact]
        public void BorrowedNoncontinuousRoiKeepsItsStrideAndOwner()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnSegmentationModel.FromOnnx(ModelBytes(), Options()))
            using (var owner = new Mat(2, 5, MatType.CV_32FC3, new Scalar(123)))
            using (Mat roi = owner.SubMat(new Rect(1, 0, 3, 2)))
            {
                roi.CopyFrom(Pixels);
                Assert.False(roi.IsContinuous);
                Assert.Equal(Expected, model.Segment(roi).ClassIndices);
                Assert.Equal(Pixels, roi.ToArray<float>());
                Assert.Equal(123F, owner.ToArray<float>()[0]);
            }
        }

        [Fact]
        public void AOneClassScoreTensorProducesZeroIndices()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            var parameters = new Image2BlobParams(new Scalar(1), new Size(3, 2));
            var options = Options(labels: new[] { "only" });
            using (var image = new Mat(2, 3, MatType.CV_32FC1, new Scalar(-9)))
            using (Mat blob = JYPPX.OpenCvSharp.Dnn.Cv2.BlobFromImages(new[] { image, image }, parameters))
            {
                var results = DnnSegmentationModel.ConvertOutput(blob, 2, options);
                Assert.Equal(2, results.Length);
                Assert.All(results, r => Assert.Equal(new int[6], r.ClassIndices));
            }
        }

        [Theory]
        [InlineData(0)]
        [InlineData(1)]
        [InlineData(2)]
        [InlineData(3)]
        public void EqualElementCountsDoNotBypassActualNchwDimensions(int mismatch)
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (Mat image = Image())
            using (Mat output = JYPPX.OpenCvSharp.Dnn.Cv2.BlobFromImages(new[] { image, image }, Options().Preprocessing))
            {
                var options = mismatch == 0 ? Options(size: new Size(2, 3)) :
                    mismatch == 1 ? Options(labels: new[] { "a", "b" }, size: new Size(3, 3)) :
                    mismatch == 2 ? Options(size: new Size(3, 4)) : Options();
                int count = mismatch == 2 ? 1 : mismatch == 3 ? 1 : 2;
                var error = Assert.Throws<DnnSegmentationOutputException>(() => DnnSegmentationModel.ConvertOutput(output, count, options));
                Assert.Equal(DnnSegmentationOutputError.Shape, error.Error);
                Assert.Equal("scores", error.OutputName);
            }
        }

        [Fact]
        public void RankAndDepthAreRejectedBeforeMaskConstruction()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (Mat image = Image())
            using (Mat blob = JYPPX.OpenCvSharp.Dnn.Cv2.BlobFromImage(image, Options().Preprocessing))
            using (var wrongDepth = new Mat())
            {
                Assert.Equal(DnnSegmentationOutputError.Shape, Assert.Throws<DnnSegmentationOutputException>(() =>
                    DnnSegmentationModel.ConvertOutput(image, 1, Options())).Error);
                blob.ConvertTo(wrongDepth, MatType.CV_64F);
                Assert.Equal(DnnSegmentationOutputError.NumericType, Assert.Throws<DnnSegmentationOutputException>(() =>
                    DnnSegmentationModel.ConvertOutput(wrongDepth, 1, Options())).Error);
            }
        }

        [Theory]
        [InlineData(float.NaN)]
        [InlineData(float.PositiveInfinity)]
        [InlineData(float.NegativeInfinity)]
        public void NonFiniteLosingScoreInTheLastBatchImageRejectsEverythingAndModelRecovers(float value)
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            float[] badPixels = (float[])Pixels.Clone(); badPixels[badPixels.Length - 1] = value;
            using (var model = DnnSegmentationModel.FromOnnx(ModelBytes(), Options()))
            using (Mat good = Image())
            using (Mat bad = Image(badPixels))
            {
                var error = Assert.Throws<DnnSegmentationOutputException>(() => model.SegmentBatch(new[] { good, bad }));
                Assert.Equal(DnnSegmentationOutputError.NonFiniteScore, error.Error);
                Assert.Equal("scores", error.OutputName);
                Assert.Equal(Expected, model.Segment(good).ClassIndices);
                Assert.False(bad.IsDisposed);
            }
        }

        [Fact]
        public void InvalidInputsAndDisposedOwnersAreRejectedWithoutConsumingBorrowedImages()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            var model = DnnSegmentationModel.FromOnnx(ModelBytes(), Options(batch: 1));
            using (model)
            using (Mat image = Image())
            using (var empty = new Mat())
            using (var wrongChannels = new Mat(2, 3, MatType.CV_8UC1))
            using (var wrongDepth = new Mat(2, 3, MatType.CV_64FC3))
            using (Mat blob = JYPPX.OpenCvSharp.Dnn.Cv2.BlobFromImage(image))
            {
                Assert.Throws<ArgumentNullException>(() => model.Segment(null!));
                Assert.Throws<ArgumentNullException>(() => model.SegmentBatch(null!));
                Assert.Throws<ArgumentException>(() => model.SegmentBatch(Array.Empty<Mat>()));
                Assert.Throws<ArgumentException>(() => model.SegmentBatch(new[] { image, image }));
                Assert.Throws<ArgumentException>(() => model.SegmentBatch(new Mat[] { null! }));
                foreach (Mat bad in new[] { empty, wrongChannels, wrongDepth, blob })
                    Assert.Throws<ArgumentException>(() => model.Segment(bad));
                Mat dead = Image(); dead.Dispose();
                Assert.Throws<ObjectDisposedException>(() => model.Segment(dead));
                Assert.Equal(Expected, model.Segment(image).ClassIndices);
                model.Dispose(); model.Dispose();
                Assert.True(model.IsDisposed);
                Assert.Throws<ObjectDisposedException>(() => model.Segment(image));
                Assert.Equal(Pixels, image.ToArray<float>());
            }
        }

        [Fact]
        public void ModelNamesAndMalformedOutputFailWithoutBreakingOtherInstances()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            Assert.Throws<ArgumentException>(() => DnnSegmentationModel.FromOnnx(ModelBytes(), Options(output: "missing")));
            using (var wrongInput = DnnSegmentationModel.FromOnnx(ModelBytes(), Options(input: "missing")))
            using (var wrongOutput = DnnSegmentationModel.FromOnnx(ModelBytes(), Options(size: new Size(2, 3))))
            using (var good = DnnSegmentationModel.FromOnnx(ModelBytes(), Options()))
            using (Mat image = Image())
            {
                Assert.Throws<OpenCvException>(() => wrongInput.Segment(image));
                Assert.Equal(DnnSegmentationOutputError.Shape, Assert.Throws<DnnSegmentationOutputException>(() => wrongOutput.Segment(image)).Error);
                Assert.Equal(Expected, good.Segment(image).ClassIndices);
            }
        }

        [Fact]
        public void ConcurrentCallsHaveIndependentMasks()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnSegmentationModel.FromOnnx(ModelBytes(), Options()))
                Parallel.For(0, 32, i =>
                {
                    using (Mat image = Image())
                    {
                        var result = model.Segment(image);
                        Assert.Equal(Expected, result.ClassIndices);
                        result.ClassIndices[0] = i + 100;
                        Assert.Equal(Expected, result.ClassIndices);
                    }
                });
        }
    }
}
