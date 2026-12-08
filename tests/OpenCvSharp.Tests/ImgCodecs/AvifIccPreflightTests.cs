using System;
using System.IO;
using System.Text;
using JYPPX.OpenCvSharp.ImgCodecs;
using ImgCodecsCv2 = JYPPX.OpenCvSharp.ImgCodecs.Cv2;

namespace JYPPX.OpenCvSharp.Tests.ImgCodecs
{
    public partial class AvifPrimaryItemPreflightTests
    {
        private const string AvifWithIcc = "AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUIAAANEbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAANsAAAAKAAAAChpaW5mAAAAAAABAAAAGmluZmUCAAAAAAEAAGF2MDFDb2xvcgAAAALDaXBycAAAAqNpcGNvAAAAFGlzcGUAAAAAAAAAAgAAAAMAAAAQcGl4aQAAAAADCAgIAAAADGF2MUOBAAwAAAACWGNvbHJwcm9mAAACTGxjbXMEQAAAbW50clJHQiBYWVogB+oADAAIAAYAAgA4YWNzcE1TRlQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAPbWAAEAAAAA0y1sY21zAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAALZGVzYwAAAQgAAAA2Y3BydAAAAUAAAABMd3RwdAAAAYwAAAAUY2hhZAAAAaAAAAAsclhZWgAAAcwAAAAUYlhZWgAAAeAAAAAUZ1hZWgAAAfQAAAAUclRSQwAAAggAAAAgZ1RSQwAAAggAAAAgYlRSQwAAAggAAAAgY2hybQAAAigAAAAkbWx1YwAAAAAAAAABAAAADGVuVVMAAAAaAAAAHABzAFIARwBCACAAYgB1AGkAbAB0AC0AaQBuAABtbHVjAAAAAAAAAAEAAAAMZW5VUwAAADAAAAAcAE4AbwAgAGMAbwBwAHkAcgBpAGcAaAB0ACwAIAB1AHMAZQAgAGYAcgBlAGUAbAB5WFlaIAAAAAAAAPbWAAEAAAAA0y1zZjMyAAAAAAABDEIAAAXe///zJQAAB5MAAP2Q///7of///aIAAAPcAADAblhZWiAAAAAAAABvoAAAOPUAAAOQWFlaIAAAAAAAACSfAAAPhAAAtsNYWVogAAAAAAAAYpcAALeHAAAY2XBhcmEAAAAAAAMAAAACZmYAAPKnAAANWQAAE9AAAApbY2hybQAAAAAAAwAAAACj1wAAVHsAAEzNAACZmgAAJmYAAA9cAAAAE2NvbHJuY2x4AAIAAgAGgAAAABhpcG1hAAAAAAAAAAEAAQUBAoMEBQAAADBtZGF0EgAKCBgAc0QICBoQMhoRAapAAHkAAP9ayz2qOiAC3mfsdRq6fO8ogA==";

        [Fact]
        public void IdentifyAvifIccReadsActualEncodedSrgbProfile()
        {
            byte[] data = Convert.FromBase64String(AvifWithIcc);
            Assert.Equal(916, data.Length);
            Assert.Equal("b239d8108e959b80b3e71eef5792118afe67ef02fa82941f4fc02b5d97b398f1",
                Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(data)).ToLowerInvariant());
            ImageIdentifyResult result = ImgCodecsCv2.Identify(data);
            AssertPrimaryFacts(result, 2, 3, 8, 3);
            Assert.True(result.IsIccProfileSizeKnown);
            Assert.Equal(588, result.IccProfileBytes);
            Assert.Equal(588, ImgCodecsCv2.Identify(new ReadOnlySpan<byte>(data)).IccProfileBytes);
            Assert.False(result.IsMetadataSizeKnown);
            using (var stream = new AvifIccShortReadStream(data))
                Assert.Equal(588, ImgCodecsCv2.Identify(stream, IccOptions(data.Length, 588)).IccProfileBytes);
            Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => ImgCodecsCv2.ImDecode(data,
                IccOptions(data.Length, 587))).Message);
        }

        [Fact]
        public void IdentifyDeterministicMutationCorpusAvifIccPreservesFactBoundaries()
        {
            byte[] data = Convert.FromBase64String(AvifWithIcc);
            for (int length = 1; length < data.Length; ++length)
            {
                byte[] prefix = new byte[length]; Array.Copy(data, prefix, length);
                VerifyAvifIccFacts(ImgCodecsCv2.Identify(prefix), length);
            }
            foreach (byte replacement in new byte[] { 0, 1, 127, 128, 255 })
            for (int offset = 0; offset < data.Length; ++offset)
            {
                if (data[offset] == replacement) continue;
                byte[] mutated = (byte[])data.Clone(); mutated[offset] = replacement;
                VerifyAvifIccFacts(ImgCodecsCv2.Identify(mutated), mutated.Length);
            }
        }

        private static void VerifyAvifIccFacts(ImageIdentifyResult result, int inputLength)
        {
            if (result.IsIccProfileSizeKnown)
            {
                Assert.True(result.IsSizeKnown);
                Assert.InRange(result.IccProfileBytes, 0, inputLength);
            }
            Assert.False(result.IsMetadataSizeKnown);
            Assert.False(result.IsFrameCountKnown);
            Assert.False(result.IsCumulativePixelCountKnown);
        }

        [Theory]
        [InlineData("prof", 588)]
        [InlineData("prof", 1)]
        [InlineData("prof", 1024)]
        [InlineData("rICC", 17)]
        public void IdentifyAvifIccCountsOnlyStoredProfileBytes(string type, int length)
        {
            byte[] data = Associated(Ispe(2, 3), Pixi(8, 3), Box("colr", Encoding.ASCII.GetBytes(type), new byte[length]));
            ImageIdentifyResult result = ImgCodecsCv2.Identify(data);
            AssertPrimaryFacts(result, 2, 3, 8, 3);
            Assert.True(result.IsIccProfileSizeKnown);
            Assert.Equal(length, result.IccProfileBytes);
            Assert.False(result.IsMetadataSizeKnown);
            Assert.False(result.IsFrameCountKnown);
        }

        [Fact]
        public void IdentifyAvifIccProvesAbsenceWithoutClaimingCompleteMetadata()
        {
            foreach (byte[] data in new[] {
                Associated(Ispe(2, 3), Pixi(8, 3)),
                Associated(Ispe(2, 3), Pixi(8, 3), Box("colr", Encoding.ASCII.GetBytes("nclx"), new byte[7])) })
            {
                ImageIdentifyResult result = ImgCodecsCv2.Identify(data);
                Assert.True(result.IsIccProfileSizeKnown);
                Assert.Equal(0, result.IccProfileBytes);
                Assert.False(result.IsMetadataSizeKnown);
            }
        }

        [Fact]
        public void IdentifyAvifIccRejectsOversizedProfileBeforeNativeDecode()
        {
            byte[] data = Associated(Ispe(2, 3), Pixi(8, 3), Box("colr", Encoding.ASCII.GetBytes("prof"), new byte[17]));
            var limits = new ImageDecodeOptions(data.Length, 100, 100, 10000, 1, true, true,
                long.MaxValue, 16, false, false);
            Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => ImgCodecsCv2.ImDecode(data, limits)).Message);
            Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => ImgCodecsCv2.ImDecode(new ReadOnlySpan<byte>(data), limits)).Message);
            using (var stream = new MemoryStream(Join(new byte[3], data)))
            {
                stream.Position = 3;
                Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => ImgCodecsCv2.ImDecode(stream, limits)).Message);
                Assert.Equal(3, stream.Position);
            }
        }

        [Theory]
        [InlineData(0, false, "prof")]
        [InlineData(0, true, "rICC")]
        [InlineData(1, false, "rICC")]
        [InlineData(1, true, "prof")]
        public void IdentifyAvifIccUsesOnlyPrimaryAssociations(byte version, bool wideIndices, string type)
        {
            uint item = version == 0 ? 7u : 70000u;
            int essential = wideIndices ? 0x8000 : 0x80;
            byte[] data = Container(Pitm(item, version), Box("iprp",
                Box("ipco", Box("colr", Encoding.ASCII.GetBytes("prof"), new byte[200]), Ispe(2, 3), Pixi(8, 3),
                    Box("colr", Encoding.ASCII.GetBytes(type), new byte[17]),
                    Box("colr", Encoding.ASCII.GetBytes("prof"), new byte[1000])),
                Ipma(version, wideIndices, Entry(1, version, wideIndices, essential | 1),
                    Entry(item, version, wideIndices, 2, 3, essential | 4))));
            ImageIdentifyResult result = ImgCodecsCv2.Identify(data);
            AssertPrimaryFacts(result, 2, 3, 8, 3);
            Assert.True(result.IsIccProfileSizeKnown);
            Assert.Equal(17, result.IccProfileBytes);
            Assert.False(result.IsMetadataSizeKnown);
        }

        [Fact]
        public void IdentifyAvifIccIgnoresUnassociatedProfilesAndAcceptsNclxAlongsideIcc()
        {
            byte[] unknown = Box("colr", new byte[] { 0xFF });
            byte[] data = Container(Pitm(1), Box("iprp", Box("ipco", Ispe(2, 3), Pixi(8, 3), unknown,
                Box("colr", Encoding.ASCII.GetBytes("prof"), new byte[1000])),
                Ipma(0, false, Entry(1, 0, false, 1, 2), Entry(2, 0, false, 3, 4))));
            Assert.Equal(0, ImgCodecsCv2.Identify(data).IccProfileBytes);
            Assert.True(ImgCodecsCv2.Identify(data).IsIccProfileSizeKnown);
            data = Associated(Ispe(2, 3), Pixi(8, 3), Box("colr", Encoding.ASCII.GetBytes("nclx"), new byte[7]),
                ExtendedBox("colr", Encoding.ASCII.GetBytes("rICC"), new byte[9]));
            Assert.Equal(9, ImgCodecsCv2.Identify(data).IccProfileBytes);
            Assert.True(ImgCodecsCv2.Identify(data).IsIccProfileSizeKnown);
        }

        [Theory]
        [InlineData("short-type")]
        [InlineData("unknown-type")]
        [InlineData("empty-icc")]
        [InlineData("short-nclx")]
        [InlineData("reserved-nclx")]
        [InlineData("duplicate-icc")]
        [InlineData("mixed-icc-types")]
        [InlineData("duplicate-nclx")]
        public void IdentifyAvifIccKeepsAmbiguousOrMalformedColourUnknown(string failure)
        {
            byte[] icc = Box("colr", Encoding.ASCII.GetBytes("prof"), new byte[17]);
            byte[] nclx = Box("colr", Encoding.ASCII.GetBytes("nclx"), new byte[7]);
            byte[][] colours;
            switch (failure)
            {
                case "short-type": colours = new[] { Box("colr", new byte[3]) }; break;
                case "unknown-type": colours = new[] { Box("colr", Encoding.ASCII.GetBytes("nclc"), new byte[6]) }; break;
                case "empty-icc": colours = new[] { Box("colr", Encoding.ASCII.GetBytes("prof")) }; break;
                case "short-nclx": colours = new[] { Box("colr", Encoding.ASCII.GetBytes("nclx"), new byte[6]) }; break;
                case "reserved-nclx": colours = new[] { Box("colr", Encoding.ASCII.GetBytes("nclx"), new byte[] { 0, 1, 0, 13, 0, 6, 1 }) }; break;
                case "duplicate-icc": colours = new[] { icc, icc }; break;
                case "mixed-icc-types": colours = new[] { icc, Box("colr", Encoding.ASCII.GetBytes("rICC"), new byte[17]) }; break;
                case "duplicate-nclx": colours = new[] { nclx, nclx }; break;
                default: throw new ArgumentOutOfRangeException(nameof(failure));
            }
            byte[][] properties = new byte[colours.Length + 2][];
            properties[0] = Ispe(2, 3); properties[1] = Pixi(8, 3);
            Array.Copy(colours, 0, properties, 2, colours.Length);
            byte[] data = Associated(properties);
            ImageIdentifyResult result = ImgCodecsCv2.Identify(data);
            AssertPrimaryFacts(result, 2, 3, 8, 3);
            Assert.False(result.IsIccProfileSizeKnown);
            Assert.Equal(0, result.IccProfileBytes);
            using (var stream = new MemoryStream(data))
            {
                Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => ImgCodecsCv2.Identify(stream,
                    IccOptions(data.Length, 1000))).Message);
                Assert.Equal(0, stream.Position);
            }
        }

        [Fact]
        public void IdentifyAvifIccLimitsAcceptTheExactBoundaryAndPreserveShortReadStreams()
        {
            byte[] data = Associated(Ispe(2, 3), Pixi(8, 3), Box("colr", Encoding.ASCII.GetBytes("prof"), new byte[17]));
            using (var seekable = new MemoryStream(Join(new byte[5], data)))
            {
                seekable.Position = 5;
                Assert.Equal(17, ImgCodecsCv2.Identify(seekable, IccOptions(data.Length, 17)).IccProfileBytes);
                Assert.Equal(5, seekable.Position);
                Assert.Throws<InvalidDataException>(() => ImgCodecsCv2.Identify(seekable, IccOptions(data.Length, 16)));
                Assert.Equal(5, seekable.Position);
            }
            using (var stream = new AvifIccShortReadStream(data))
            {
                Assert.Equal(17, ImgCodecsCv2.Identify(stream, IccOptions(data.Length, 17)).IccProfileBytes);
                Assert.Equal(data.Length, stream.BytesRead);
            }
        }

        private static ImageDecodeOptions IccOptions(long bytes, long iccBytes) =>
            new ImageDecodeOptions(bytes, 100, 100, 10000, 1, true, true, long.MaxValue, iccBytes, false, true);

        private sealed class AvifIccShortReadStream : Stream
        {
            private readonly byte[] data;
            public int BytesRead { get; private set; }
            public AvifIccShortReadStream(byte[] bytes) { data = bytes; }
            public override bool CanRead => true;
            public override bool CanSeek => false;
            public override bool CanWrite => false;
            public override long Length => throw new NotSupportedException();
            public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
            public override int Read(byte[] buffer, int offset, int count)
            {
                if (count == 0 || BytesRead == data.Length) return 0;
                buffer[offset] = data[BytesRead++]; return 1;
            }
            public override void Flush() { }
            public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
            public override void SetLength(long value) => throw new NotSupportedException();
            public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        }
    }
}
