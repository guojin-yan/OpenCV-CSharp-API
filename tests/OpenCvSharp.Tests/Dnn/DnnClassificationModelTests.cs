using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Threading.Tasks;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.Dnn;

namespace JYPPX.OpenCvSharp.Tests.Dnn
{
    public sealed class DnnClassificationModelTests
    {
        internal static byte[] ModelBytes()
        {
            return Convert.FromBase64String(File.ReadAllText(Path.Combine(AppContext.BaseDirectory,
                "Dnn", "Fixtures", "classification-flatten.onnx.base64")));
        }

        private static string Hash(byte[] bytes)
        {
            using (SHA256 algorithm = SHA256.Create())
                return BitConverter.ToString(algorithm.ComputeHash(bytes)).Replace("-", "").ToLowerInvariant();
        }

        private static DnnClassificationModelOptions Options(byte[]? bytes = null, int batch = 4,
            string output = "scores", string input = "input", string[]? labels = null, Image2BlobParams? preprocessing = null)
        {
            return new DnnClassificationModelOptions(new DnnModelProvenance(Hash(bytes ?? ModelBytes()),
                "repository synthetic Flatten fixture", "Apache-2.0", "float32-1x3-v1"), input, output,
                preprocessing ?? new Image2BlobParams(new Scalar(1), new Size(3, 1)), 1,
                labels ?? new[] { "first", "second", "third" }, batch);
        }

        private static Mat Image(params float[] values)
        {
            var result = new Mat(1, values.Length, MatType.CV_32FC1);
            result.CopyFrom(values);
            return result;
        }

        [Theory]
        [InlineData("")]
        [InlineData("abc")]
        [InlineData("gggggggggggggggggggggggggggggggggggggggggggggggggggggggggggggggg")]
        public void InvalidProvenanceHashFailsBeforeNativeLoad(string hash)
        {
            Assert.Throws<ArgumentException>(() => new DnnModelProvenance(hash, "source", "license", "revision"));
        }

        [Theory]
        [InlineData(" ")]
        [InlineData("bad\0name")]
        public void InvalidProvenanceTextIsRejected(string value)
        {
            Assert.Throws<ArgumentException>(() => new DnnModelProvenance(new string('a', 64), value, "license", "revision"));
            Assert.Throws<ArgumentException>(() => new DnnModelProvenance(new string('a', 64), "source", value, "revision"));
            Assert.Throws<ArgumentException>(() => new DnnModelProvenance(new string('a', 64), "source", "license", value));
        }

        [Fact]
        public void OptionsValidateShapePreprocessingNamesAndBatchWithoutNativeRuntime()
        {
            Assert.Throws<ArgumentException>(() => Options(output: "bad\0output"));
            Assert.Throws<ArgumentException>(() => Options(input: " "));
            Assert.Throws<ArgumentException>(() => Options(labels: Array.Empty<string>()));
            Assert.Throws<ArgumentException>(() => Options(labels: new[] { "valid", null! }));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(batch: 0));
            Assert.Throws<ArgumentOutOfRangeException>(() => Options(batch: int.MaxValue));
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams()));
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams(new Scalar(1), new Size(3, 1), ddepth: MatType.CV_8U)));
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams(new Scalar(1), new Size(3, 1), dataLayout: DnnDataLayout.Nhwc)));
            Assert.Throws<ArgumentException>(() => Options(preprocessing: new Image2BlobParams(new Scalar(double.NaN), new Size(3, 1))));
            var provenance = Options().Provenance;
            Assert.Throws<ArgumentOutOfRangeException>(() => new DnnClassificationModelOptions(provenance, "input", "scores",
                new Image2BlobParams(new Scalar(1), new Size(3, 1)), 2, new[] { "a" }));
        }

        [Fact]
        public void CallerArraysAndHashCaseDoNotMutateTheContract()
        {
            string[] labels = { "a", "b", "c" };
            var options = Options(labels: labels);
            labels[0] = "changed";
            options.Labels[1] = "also changed";
            Assert.Equal(new[] { "a", "b", "c" }, options.Labels);
            var provenance = new DnnModelProvenance(new string('A', 64), "source", "license", "revision");
            Assert.Equal(new string('a', 64), provenance.ModelSha256);
        }

        [Fact]
        public void ModelHashMismatchIsRejectedWithoutNativeRuntime()
        {
            byte[] bytes = ModelBytes();
            Assert.Equal("f045925df15ac196dd352dfc88bdcfc660c1569c642bd2a751f8da464aaf4618", Hash(bytes));
            bytes[0] ^= 1;
            Assert.Throws<ArgumentException>(() => DnnClassificationModel.FromOnnx(bytes, Options()));
            Assert.Throws<ArgumentNullException>(() => DnnClassificationModel.FromOnnx(null!, Options()));
            Assert.Throws<ArgumentException>(() => DnnClassificationModel.FromOnnx(Array.Empty<byte>(), Options()));
            Assert.Throws<ArgumentNullException>(() => DnnClassificationModel.FromOnnx(ModelBytes(), null!));
        }

        [Fact]
        public void NativeBatchHasIndependentOrderedResultsAndLowestIndexTies()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            byte[] bytes = ModelBytes();
            DnnClassificationResult[] results;
            using (var model = DnnClassificationModel.FromOnnx(bytes, Options()))
            using (Mat a = Image(-1, 4, 2))
            using (Mat b = Image(7, 7, -3))
            {
                Array.Clear(bytes, 0, bytes.Length);
                results = model.ClassifyBatch(new[] { a, b });
                Assert.Equal(2, results.Length);
                Assert.Equal(new[] { -1F, 4F, 2F }, a.ToArray<float>());
                Assert.Equal(new[] { 7F, 7F, -3F }, b.ToArray<float>());
                Assert.Equal(new[] { 1, 0 }, results.Select(r => r.ClassIndex));
                Assert.Equal(new[] { "second", "first" }, results.Select(r => r.Label));
                Assert.Equal(new[] { 4F, 7F }, results.Select(r => r.Score));
                results[0].Scores[0] = 999;
                using (Mat replacement = Image(0, 1, 9)) Assert.Equal(2, model.Classify(replacement).ClassIndex);
            }
            Assert.Equal(new[] { -1F, 4F, 2F }, results[0].Scores);
            Assert.Equal(new[] { 7F, 7F, -3F }, results[1].Scores);
        }

        [Fact]
        public void ByteImagesAndChangingBatchSizesFollowTheExplicitContract()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnClassificationModel.FromOnnx(ModelBytes(), Options()))
            using (var image = new Mat(1, 3, MatType.CV_8UC1))
            {
                image.CopyFrom(new byte[] { 9, 3, 1 });
                foreach (int count in new[] { 1, 4, 2, 1 })
                {
                    DnnClassificationResult[] result = model.ClassifyBatch(Enumerable.Repeat(image, count).ToArray());
                    Assert.Equal(count, result.Length);
                    Assert.All(result, item => Assert.Equal(new[] { 9F, 3F, 1F }, item.Scores));
                }
                Assert.Equal(new byte[] { 9, 3, 1 }, image.ToArray<byte>());
            }
        }

        [Fact]
        public void ExplicitScaleAndMeanAffectScores()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            var parameters = new Image2BlobParams(new Scalar(2), new Size(3, 1), new Scalar(1));
            using (var model = DnnClassificationModel.FromOnnx(ModelBytes(), Options(preprocessing: parameters)))
            using (Mat image = Image(1, 2, 3))
                Assert.Equal(new[] { 0F, 2F, 4F }, model.Classify(image).Scores);
        }

        [Fact]
        public void NativeInputValidationDoesNotConsumeImagesAndDisposedModelRejectsCalls()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            var model = DnnClassificationModel.FromOnnx(ModelBytes(), Options(batch: 1));
            using (Mat image = Image(1, 2, 3))
            using (var empty = new Mat())
            using (var wrongDepth = new Mat(1, 3, MatType.CV_64FC1))
            using (var wrongChannels = new Mat(1, 3, MatType.CV_8UC3))
            {
                try
                {
                    Assert.Throws<ArgumentNullException>(() => model.Classify(null!));
                    Assert.Throws<ArgumentNullException>(() => model.ClassifyBatch(null!));
                    Assert.Throws<ArgumentException>(() => model.ClassifyBatch(Array.Empty<Mat>()));
                    Assert.Throws<ArgumentException>(() => model.ClassifyBatch(new[] { image, image }));
                    Assert.Throws<ArgumentException>(() => model.ClassifyBatch(new Mat[] { null! }));
                    Assert.Throws<ArgumentException>(() => model.Classify(empty));
                    Assert.Throws<ArgumentException>(() => model.Classify(wrongDepth));
                    Assert.Throws<ArgumentException>(() => model.Classify(wrongChannels));
                    empty.Dispose();
                    Assert.Throws<ObjectDisposedException>(() => model.Classify(empty));
                    Assert.Equal(2, model.Classify(image).ClassIndex);
                }
                finally { model.Dispose(); model.Dispose(); }
                Assert.True(model.IsDisposed);
                Assert.False(image.IsDisposed);
                Assert.Throws<ObjectDisposedException>(() => model.Classify(image));
            }
        }

        [Theory]
        [InlineData(float.NaN)]
        [InlineData(float.PositiveInfinity)]
        [InlineData(float.NegativeInfinity)]
        public void NonFiniteOutputRejectsEntireBatchAndModelRecovers(float value)
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnClassificationModel.FromOnnx(ModelBytes(), Options()))
            using (Mat good = Image(1, 2, 3))
            using (Mat bad = Image(1, value, 3))
            {
                var error = Assert.Throws<DnnClassificationOutputException>(() => model.ClassifyBatch(new[] { good, bad }));
                Assert.Equal(DnnClassificationOutputError.NonFiniteScore, error.Error);
                Assert.Equal("scores", error.OutputName);
                Assert.False(bad.IsDisposed);
                Assert.Equal(new[] { 1F, 2F, 3F }, model.Classify(good).Scores);
            }
        }

        [Fact]
        public void NativeShapeAndNameFailuresAreNotEmptyClassificationResults()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var model = DnnClassificationModel.FromOnnx(ModelBytes(), Options(labels: new[] { "a", "b" })))
            using (Mat image = Image(1, 2, 3))
            {
                var error = Assert.Throws<DnnClassificationOutputException>(() => model.Classify(image));
                Assert.Equal(DnnClassificationOutputError.Shape, error.Error);
            }
            Assert.Throws<ArgumentException>(() => DnnClassificationModel.FromOnnx(ModelBytes(), Options(output: "missing")));
            using (var model = DnnClassificationModel.FromOnnx(ModelBytes(), Options(input: "missing")))
            using (Mat image = Image(1, 2, 3))
                Assert.Throws<OpenCvException>(() => model.Classify(image));
            byte[] identity = DnnFixture.ReadIdentityOnnx();
            using (var model = DnnClassificationModel.FromOnnx(identity, Options(identity, output: "output")))
            using (Mat image = Image(1, 2, 3))
                Assert.Equal(DnnClassificationOutputError.Shape,
                    Assert.Throws<DnnClassificationOutputException>(() => model.Classify(image)).Error);
        }

        [Fact]
        public void NumericTypeValidationRejectsAnActualWrongTypeMat()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            using (var output = new Mat(2, 3, MatType.CV_64FC1))
                Assert.Equal(DnnClassificationOutputError.NumericType,
                    Assert.Throws<DnnClassificationOutputException>(() => DnnClassificationModel.ConvertOutput(output, 2, Options())).Error);
        }

        [Fact]
        public async Task ConcurrentInferenceAndDisposalKeepOwnersIndependent()
        {
            if (!TestEnvironment.IsNativeSmokeEnabled()) return;
            var model = DnnClassificationModel.FromOnnx(ModelBytes(), Options());
            try
            {
                var tasks = Enumerable.Range(0, 16).Select(i => Task.Run(() =>
                {
                    using (Mat image = Image(i, i + 1, i + 2))
                    {
                        for (int j = 0; j < 4; j++) Assert.Equal(new[] { (float)i, i + 1F, i + 2F }, model.Classify(image).Scores);
                    }
                }));
                await Task.WhenAll(tasks);
                await Task.WhenAll(Enumerable.Range(0, 16).Select(i => Task.Run(() =>
                {
                    if ((i & 1) == 0) model.Dispose();
                    else using (Mat image = Image(1, 2, 3))
                    {
                        try { Assert.Equal(2, model.Classify(image).ClassIndex); }
                        catch (ObjectDisposedException) { }
                        Assert.False(image.IsDisposed);
                    }
                })));
                Assert.True(model.IsDisposed);
            }
            finally { model.Dispose(); }
        }
    }
}
