using System;
using System.IO;
using System.Text;
using JYPPX.OpenCvSharp.ImgCodecs;
using Codec = JYPPX.OpenCvSharp.ImgCodecs.Cv2;

namespace JYPPX.OpenCvSharp.Tests.ImgCodecs
{
    public class Jp2IccPreflightTests
    {
        private const string WithIcc = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAJ1anAyaAAAABZpaGRyAAAAAwAAAAQAAwcHAAAAAAJXY29scgIAAAAAAkxsY21zBEAAAG1udHJSR0IgWFlaIAfqAAwACAAGAAIAOGFjc3BNU0ZUAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD21gABAAAAANMtbGNtcwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAC2Rlc2MAAAEIAAAANmNwcnQAAAFAAAAATHd0cHQAAAGMAAAAFGNoYWQAAAGgAAAALHJYWVoAAAHMAAAAFGJYWVoAAAHgAAAAFGdYWVoAAAH0AAAAFHJUUkMAAAIIAAAAIGdUUkMAAAIIAAAAIGJUUkMAAAIIAAAAIGNocm0AAAIoAAAAJG1sdWMAAAAAAAAAAQAAAAxlblVTAAAAGgAAABwAcwBSAEcAQgAgAGIAdQBpAGwAdAAtAGkAbgAAbWx1YwAAAAAAAAABAAAADGVuVVMAAAAwAAAAHABOAG8AIABjAG8AcAB5AHIAaQBnAGgAdAAsACAAdQBzAGUAIABmAHIAZQBlAGwAeVhZWiAAAAAAAAD21gABAAAAANMtc2YzMgAAAAAAAQxCAAAF3v//8yUAAAeTAAD9kP//+6H///2iAAAD3AAAwG5YWVogAAAAAAAAb6AAADj1AAADkFhZWiAAAAAAAAAknwAAD4QAALbDWFlaIAAAAAAAAGKXAAC3hwAAGNlwYXJhAAAAAAADAAAAAmZmAADypwAADVkAABPQAAAKW2Nocm0AAAAAAAMAAAAAo9cAAFR7AABMzQAAmZoAACZmAAAPXAAAALpqcDJj/0//UQAvAAAAAAAEAAAAAwAAAAAAAAAAAAAABAAAAAMAAAAAAAAAAAADBwEBBwEBBwEB/1IADAAAAAEAAAQEAAH/XAAEQED/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAABCAAH/k8+0OAl/cFItSijdaXIxQA2Tz7Q8CYfaMvl2Km+O9lYYRpw/z7Q4C6BVtZNRCC2Rmsrl5F//2Q==";
        private const string WithoutIcc = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAAAwAAAAQAAwcHAAAAAAAPY29scgEAAAAAABAAAAC6anAyY/9P/1EALwAAAAAABAAAAAMAAAAAAAAAAAAAAAQAAAADAAAAAAAAAAAAAwcBAQcBAQcBAf9SAAwAAAABAAAEBAAB/1wABEBA/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAQgAB/5PPtDgJf3BSLUoo3WlyMUANk8+0PAmH2jL5dipvjvZWGEacP8+0OAugVbWTUQgtkZrK5eRf/9k=";

        [Theory]
        [InlineData(true, 588)]
        [InlineData(false, 0)]
        public void IdentifyJp2IccReadsIndependentlyDecodedFixtures(bool profile, int bytes)
        {
            byte[] data = Fixture(profile);
            ImageIdentifyResult result = Codec.Identify(data);
            AssertFacts(result, bytes);
            AssertFacts(Codec.Identify(new ReadOnlySpan<byte>(data)), bytes);
            using (var stream = new MemoryStream(Join(new byte[5], data)))
            {
                stream.Position = 5;
                AssertFacts(Codec.Identify(stream, Options(data.Length, Math.Max(1, bytes), true)), bytes);
                Assert.Equal(5, stream.Position);
            }
            using (var stream = new ShortReadStream(data))
            {
                AssertFacts(Codec.Identify(stream, Options(data.Length, Math.Max(1, bytes), true)), bytes);
                Assert.Equal(data.Length, stream.BytesRead);
            }
        }

        [Theory]
        [InlineData(1, false)]
        [InlineData(17, false)]
        [InlineData(588, false)]
        [InlineData(1024, false)]
        [InlineData(1, true)]
        [InlineData(17, true)]
        [InlineData(588, true)]
        [InlineData(1024, true)]
        public void IdentifyJp2IccCountsStoredBytesWithoutParsingOrCopyingProfileContents(int size, bool extended)
        {
            byte[] profile = new byte[size];
            Array.Fill(profile, (byte)255);
            byte[] data = Colors(Color(2, profile, extended));
            AssertFacts(Codec.Identify(data), size);
        }

        [Theory]
        [InlineData(0)]
        [InlineData(1)]
        [InlineData(2)]
        [InlineData(3)]
        public void IdentifyJp2IccProvesAbsenceFromSupportedColourEnvelopes(int kind)
        {
            byte[] data = kind == 0 ? Colors() : Colors(Color(1,
                kind == 3 ? Join(Be32(14), new byte[28]) : Be32(kind == 2 ? 14U : 16U)));
            AssertFacts(Codec.Identify(data), 0);
        }

        [Theory]
        [InlineData(false)]
        [InlineData(true)]
        public void IdentifyJp2IccBudgetsEveryStoredProfileRegardlessOfDecoderColourSelection(bool enumeratedFirst)
        {
            byte[] data = Colors(enumeratedFirst ? Color(1, Be32(16)) : Color(2, new byte[13]),
                Color(2, new byte[17]), Color(2, new byte[19]));
            AssertFacts(Codec.Identify(data), enumeratedFirst ? 36 : 49);
        }

        [Theory]
        [InlineData(0)]
        [InlineData(3)]
        [InlineData(255)]
        public void IdentifyJp2IccKeepsUnknownColourMethodsUnknown(int method)
        {
            byte[] data = Colors(Color(2, new byte[17]), Color(method, new byte[23]));
            AssertUnknownIcc(Codec.Identify(data));
            AssertStrictUnknownRejected(data);
        }

        [Theory]
        [InlineData(0)]
        [InlineData(1)]
        [InlineData(2)]
        [InlineData(3)]
        public void IdentifyJp2IccRejectsIncompleteColourAndEmptyProfileEnvelopes(int length)
        {
            byte[] body = new byte[length];
            if (length != 0) body[0] = 2;
            byte[] data = Colors(Box("colr", body));
            AssertUnknownIcc(Codec.Identify(data));
            AssertStrictUnknownRejected(data);
        }

        [Theory]
        [InlineData(0)]
        [InlineData(1)]
        [InlineData(2)]
        [InlineData(3)]
        [InlineData(5)]
        public void IdentifyJp2IccDoesNotProveAbsenceFromMalformedEnumeratedColour(int size)
        {
            byte[] data = Colors(Color(1, new byte[size]));
            AssertUnknownIcc(Codec.Identify(data));
        }

        [Fact]
        public void IdentifyJp2IccDoesNotTreatOpaqueTopLevelColourBoxesAsImageProfiles()
        {
            byte[] data = Join(Fixture(false), Color(2, new byte[100]));
            AssertFacts(Codec.Identify(data), 0);
        }

        [Fact]
        public void IdentifyJp2IccRejectsOversizedProfilesBeforeAnyNativeDecode()
        {
            byte[] data = Fixture(true);
            ImageDecodeOptions limits = Options(data.Length, 587, false);
            Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => Codec.ImDecode(data, limits)).Message);
            Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => Codec.ImDecode(new ReadOnlySpan<byte>(data), limits)).Message);
            using (var stream = new MemoryStream(Join(new byte[5], data)))
            {
                stream.Position = 5;
                Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => Codec.ImDecode(stream, limits)).Message);
                Assert.Equal(5, stream.Position);
            }
            using (var stream = new ShortReadStream(data))
            {
                Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => Codec.ImDecode(stream, limits)).Message);
                Assert.Equal(data.Length, stream.BytesRead);
            }
        }

        [Fact]
        public void IdentifyJp2IccStillHonorsInputLimitsAndRestoresPosition()
        {
            byte[] data = Fixture(true);
            using (var stream = new MemoryStream(Join(new byte[5], data)))
            {
                stream.Position = 5;
                Assert.Contains("input byte", Assert.Throws<InvalidDataException>(() => Codec.Identify(stream,
                    Options(data.Length - 1, 588, true))).Message);
                Assert.Equal(5, stream.Position);
            }
            using (var stream = new ShortReadStream(data))
            {
                Assert.Contains("input byte", Assert.Throws<InvalidDataException>(() => Codec.Identify(stream,
                    Options(data.Length - 1, 588, true))).Message);
                Assert.InRange(stream.BytesRead, data.Length, data.Length);
            }
        }

        [Theory]
        [InlineData("truncated")]
        [InlineData("trailing-byte")]
        [InlineData("duplicate-header")]
        [InlineData("duplicate-stream")]
        [InlineData("geometry-mismatch")]
        public void IdentifyJp2IccRequiresUnambiguousBoundedContainerAndMatchingCodestream(string kind)
        {
            byte[] data = Fixture(true);
            if (kind == "truncated") Array.Resize(ref data, data.Length - 1);
            else if (kind == "trailing-byte") data = Join(data, new byte[1]);
            else if (kind == "duplicate-header") data = Join(data, Box("jp2h", Array.Empty<byte>()));
            else if (kind == "duplicate-stream") data = Join(data, Box("jp2c", new byte[1]));
            else { data = (byte[])data.Clone(); data[51] ^= 1; }
            ImageIdentifyResult result = Codec.Identify(data);
            Assert.False(result.IsIccProfileSizeKnown);
            Assert.False(result.IsMetadataSizeKnown);
        }

        [Fact]
        public void IdentifyDeterministicMutationCorpusJp2IccPreservesFactBoundaries()
        {
            byte[] original = Fixture(true);
            for (int length = 1; length < original.Length; ++length)
            {
                byte[] prefix = new byte[length]; Array.Copy(original, prefix, length);
                CheckMutation(Codec.Identify(prefix), prefix.Length);
            }
            foreach (byte replacement in new byte[] { 0, 1, 127, 128, 255 })
            for (int offset = 0; offset < original.Length; ++offset)
            {
                if (original[offset] == replacement) continue;
                byte[] mutation = (byte[])original.Clone(); mutation[offset] = replacement;
                CheckMutation(Codec.Identify(mutation), mutation.Length);
            }
        }

        private static void CheckMutation(ImageIdentifyResult result, int length)
        {
            if (result.IsIccProfileSizeKnown)
            {
                Assert.True(result.IsSizeKnown);
                Assert.InRange(result.IccProfileBytes, 0, length);
            }
            Assert.False(result.IsMetadataSizeKnown);
            Assert.False(result.IsFrameCountKnown);
            Assert.False(result.IsCumulativePixelCountKnown);
        }

        private static void AssertFacts(ImageIdentifyResult result, long bytes)
        {
            Assert.Equal("jp2", result.Format);
            Assert.True(result.IsSizeKnown); Assert.Equal(4, result.Width); Assert.Equal(3, result.Height);
            Assert.True(result.IsPixelFormatKnown); Assert.Equal(8, result.BitDepth); Assert.Equal(3, result.ChannelCount);
            Assert.True(result.IsIccProfileSizeKnown); Assert.Equal(bytes, result.IccProfileBytes);
            Assert.False(result.IsMetadataSizeKnown); Assert.False(result.IsFrameCountKnown);
            Assert.False(result.IsCumulativePixelCountKnown); Assert.False(result.IsEstimatedPixelBytesKnown);
        }

        private static void AssertUnknownIcc(ImageIdentifyResult result)
        {
            Assert.True(result.IsSizeKnown); Assert.True(result.IsPixelFormatKnown);
            Assert.False(result.IsIccProfileSizeKnown); Assert.False(result.IsMetadataSizeKnown);
        }

        private static void AssertStrictUnknownRejected(byte[] data)
        {
            using (var stream = new MemoryStream(data))
                Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => Codec.Identify(stream,
                    Options(data.Length, long.MaxValue, true))).Message);
        }

        private static ImageDecodeOptions Options(int input, long icc, bool strict)
        {
            return new ImageDecodeOptions(input, 100, 100, 10000, 1, true, true,
                long.MaxValue, icc, false, strict);
        }

        private static byte[] Fixture(bool icc) { return Convert.FromBase64String(icc ? WithIcc : WithoutIcc); }

        private static byte[] Colors(params byte[][] colors)
        {
            byte[] data = Fixture(false);
            using (var output = new MemoryStream())
            {
                for (int offset = 0; offset < data.Length;)
                {
                    int size = Read32(data, offset);
                    byte[] part = new byte[size]; Array.Copy(data, offset, part, 0, size);
                    if (Encoding.ASCII.GetString(data, offset + 4, 4) == "jp2h")
                    {
                        byte[] header = new byte[22]; Array.Copy(data, offset + 8, header, 0, 22);
                        part = Box("jp2h", Join(header, Join(colors)));
                    }
                    output.Write(part, 0, part.Length); offset += size;
                }
                return output.ToArray();
            }
        }

        private static byte[] Color(int method, byte[] body, bool extended = false)
        {
            return Box("colr", Join(new byte[] { (byte)method, 0, 0 }, body), extended);
        }

        private static byte[] Box(string type, byte[] body, bool extended = false)
        {
            return extended ? Join(Be32(1), Encoding.ASCII.GetBytes(type), new byte[4], Be32((uint)body.Length + 16), body) :
                Join(Be32((uint)body.Length + 8), Encoding.ASCII.GetBytes(type), body);
        }

        private static byte[] Be32(uint value) { return new[] { (byte)(value >> 24), (byte)(value >> 16), (byte)(value >> 8), (byte)value }; }
        private static int Read32(byte[] data, int offset) { return data[offset] << 24 | data[offset + 1] << 16 | data[offset + 2] << 8 | data[offset + 3]; }
        private static byte[] Join(params byte[][] parts)
        {
            using (var stream = new MemoryStream())
            {
                foreach (byte[] part in parts) stream.Write(part, 0, part.Length);
                return stream.ToArray();
            }
        }

        private sealed class ShortReadStream : Stream
        {
            private readonly byte[] data;
            public int BytesRead { get; private set; }
            public ShortReadStream(byte[] bytes) { data = bytes; }
            public override bool CanRead { get { return true; } }
            public override bool CanSeek { get { return false; } }
            public override bool CanWrite { get { return false; } }
            public override long Length { get { throw new NotSupportedException(); } }
            public override long Position { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
            public override int Read(byte[] buffer, int offset, int count)
            {
                int size = Math.Min(Math.Min(count, 3), data.Length - BytesRead);
                Array.Copy(data, BytesRead, buffer, offset, size); BytesRead += size; return size;
            }
            public override void Flush() { }
            public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
            public override void SetLength(long value) { throw new NotSupportedException(); }
            public override void Write(byte[] buffer, int offset, int count) { throw new NotSupportedException(); }
        }
    }
}
