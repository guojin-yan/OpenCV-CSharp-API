using System;
using System.Collections.Generic;
using System.IO;
using JYPPX.OpenCvSharp.ImgCodecs;
using Codec = JYPPX.OpenCvSharp.ImgCodecs.Cv2;

namespace JYPPX.OpenCvSharp.Tests.ImgCodecs
{
    public class TiffIccPreflightTests
    {
        [Theory]
        [InlineData(false, false)]
        [InlineData(false, true)]
        [InlineData(true, false)]
        [InlineData(true, true)]
        public void IdentifyTiffIccMeasuresInlineAndExternalStoredPayloads(bool big, bool endian)
        {
            foreach (int length in new[] { 1, 4, 5, 8, 9, 17, 588 })
            {
                byte[] data = Tiff(big, endian, Page(Profile(length)));
                AssertIcc(Codec.Identify(data), length, 1);
                AssertIcc(Codec.Identify(new ReadOnlySpan<byte>(data)), length, 1);
            }
        }

        [Theory]
        [InlineData(false, false)]
        [InlineData(false, true)]
        [InlineData(true, false)]
        [InlineData(true, true)]
        public void IdentifyTiffIccProvesAbsenceOnlyAfterTheCompleteMainPageChain(bool big, bool endian)
        {
            AssertIcc(Codec.Identify(Tiff(big, endian, Page(), Page())), 0, 2);
            AssertIcc(Codec.Identify(Tiff(big, endian, Page(Profile(11)), Page(), Page(Profile(13)))), 24, 3);
        }

        [Theory]
        [InlineData(false, false)]
        [InlineData(false, true)]
        [InlineData(true, false)]
        [InlineData(true, true)]
        public void IdentifyTiffIccCountsSharedStorageForEveryPageDeclaration(bool big, bool endian)
        {
            const int pages = 32, size = 4096;
            var entries = new Entry[pages][];
            for (int i = 0; i < pages; ++i) entries[i] = Page(Profile(size));
            byte[] data = Tiff(big, endian, entries);
            int header = big ? 16 : 8, count = big ? 8 : 2, slot = big ? 8 : 4, entry = big ? 20 : 12;
            int directory = count + 5 * entry + slot, payload = header + pages * directory;
            for (int i = 0; i < pages; ++i)
                Write(data, header + i * directory + count + 4 * entry + (big ? 12 : 8), (ulong)payload, slot, endian);
            Array.Resize(ref data, payload + size);
            Assert.True((long)pages * size > data.Length);
            AssertIcc(Codec.Identify(data), (long)pages * size, pages);
        }

        [Theory]
        [InlineData(false, false)]
        [InlineData(false, true)]
        [InlineData(true, false)]
        [InlineData(true, true)]
        public void IdentifyTiffIccKeepsDuplicateEmptyAndWrongTypedDeclarationsUnknown(bool big, bool endian)
        {
            var cases = new List<Entry[]> { Page(Profile(0)), Page(Profile(17), Profile(23)) };
            foreach (int type in new[] { 1, 2, 3, 4 })
                cases.Add(Page(new Entry(34675, type, 1, new byte[type == 3 ? 2 : type == 4 ? 4 : 1])));
            foreach (Entry[] page in cases)
            {
                byte[] data = Tiff(big, endian, page);
                ImageIdentifyResult result = Codec.Identify(data);
                Assert.True(result.IsSizeKnown); Assert.True(result.IsPixelFormatKnown);
                Assert.True(result.IsFrameCountKnown);
                AssertUnknownIcc(result);
                AssertStrictRejected(data);
            }
        }

        [Theory]
        [InlineData(false, false)]
        [InlineData(false, true)]
        [InlineData(true, false)]
        [InlineData(true, true)]
        public void IdentifyTiffIccKeepsUnexpandedDirectoryTreesUnknown(bool big, bool endian)
        {
            foreach (int pointer in new[] { 330, 34665, 34853, 40965 })
            {
                byte[] data = Tiff(big, endian, Page(Profile(17), new Entry(pointer, 4, 1, new byte[4])));
                AssertUnknownIcc(Codec.Identify(data));
                Assert.True(Codec.Identify(data).IsFrameCountKnown);
                AssertStrictRejected(data);
            }
            byte[] typed = Tiff(big, endian, Page(Profile(17), new Entry(65000, big ? 18 : 13, 1, new byte[big ? 8 : 4])));
            AssertUnknownIcc(Codec.Identify(typed));
            AssertStrictRejected(typed);
        }

        [Theory]
        [InlineData(false, false)]
        [InlineData(false, true)]
        [InlineData(true, false)]
        [InlineData(true, true)]
        public void IdentifyTiffIccDoesNotTrustTruncatedOrOutOfRangeProfileStorage(bool big, bool endian)
        {
            byte[] data = Tiff(big, endian, Page(Profile(17)));
            for (int length = 1; length < data.Length; ++length)
            {
                byte[] prefix = new byte[length]; Array.Copy(data, prefix, length);
                AssertUnknownIcc(Codec.Identify(prefix));
            }
            int start = (big ? 16 : 8) + (big ? 8 : 2) + 4 * (big ? 20 : 12);
            foreach (ulong offset in new[] { (ulong)data.Length, (ulong)data.Length + 1, ulong.MaxValue })
            {
                byte[] invalid = (byte[])data.Clone();
                Write(invalid, start + (big ? 12 : 8), offset, big ? 8 : 4, endian);
                AssertUnknownIcc(Codec.Identify(invalid)); AssertStrictRejected(invalid);
            }
            byte[] invalidCount = (byte[])data.Clone();
            Write(invalidCount, start + 4, ulong.MaxValue, big ? 8 : 4, endian);
            AssertUnknownIcc(Codec.Identify(invalidCount)); AssertStrictRejected(invalidCount);
        }

        [Theory]
        [InlineData(false, false)]
        [InlineData(false, true)]
        [InlineData(true, false)]
        [InlineData(true, true)]
        public void TiffIccLimitsRejectBeforeNativeDecodeAndPreserveStreamSemantics(bool big, bool endian)
        {
            byte[] data = Tiff(big, endian, Page(Profile(11)), Page(Profile(13)));
            ImageDecodeOptions over = Options(data.Length, 23, false);
            Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => Codec.ImDecode(data, over)).Message);
            Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => Codec.ImDecode(new ReadOnlySpan<byte>(data), over)).Message);
            byte[] prefixed = new byte[data.Length + 3]; Array.Copy(data, 0, prefixed, 3, data.Length);
            using (var stream = new MemoryStream(prefixed))
            {
                stream.Position = 3;
                Assert.Throws<InvalidDataException>(() => Codec.ImDecode(stream, over));
                Assert.Equal(3, stream.Position);
                AssertIcc(Codec.Identify(stream, Options(data.Length, 24, true)), 24, 2);
                Assert.Equal(3, stream.Position);
            }
            using (var stream = new ShortReadStream(data))
            {
                Assert.Throws<InvalidDataException>(() => Codec.ImDecode(stream, over));
                Assert.Equal(data.Length, stream.BytesRead);
            }
            using (var stream = new ShortReadStream(data))
            {
                AssertIcc(Codec.Identify(stream, Options(data.Length, 24, true)), 24, 2);
                Assert.Equal(data.Length, stream.BytesRead);
            }
        }

        [Fact]
        public void TiffIccUsesTheDefaultLimitWithoutClaimingCompleteMetadata()
        {
            byte[] data = Tiff(false, false, Page(Profile(4 * 1024 * 1024 + 1)));
            Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => Codec.ImDecode(data, new ImageDecodeOptions())).Message);
            byte[] absent = Tiff(false, false, Page());
            using (var stream = new MemoryStream(absent))
                Assert.Throws<InvalidDataException>(() => Codec.Identify(stream, new ImageDecodeOptions(
                    absent.Length, 100, 100, 10000, 1, true, true, long.MaxValue, long.MaxValue, true, false)));
        }

        [Fact]
        public void IdentifyTiffIccMutationCorpusPreservesKnownFactBounds()
        {
            foreach (bool big in new[] { false, true })
            foreach (bool endian in new[] { false, true })
            {
                byte[] original = Tiff(big, endian, Page(Profile(17)), Page(Profile(23)));
                foreach (byte value in new byte[] { 0, 1, 255 })
                for (int offset = 0; offset < original.Length; ++offset)
                {
                    byte[] data = (byte[])original.Clone(); data[offset] = value;
                    ImageIdentifyResult result = Codec.Identify(data);
                    if (result.IsIccProfileSizeKnown)
                    {
                        Assert.True(result.IsFrameCountKnown);
                        Assert.InRange(result.IccProfileBytes, 0, (long)result.FrameCount * data.Length);
                    }
                    Assert.False(result.IsMetadataSizeKnown);
                }
            }
        }

        private static void AssertIcc(ImageIdentifyResult result, long length, int pages)
        {
            Assert.True(result.IsIccProfileSizeKnown); Assert.Equal(length, result.IccProfileBytes);
            Assert.True(result.IsSizeKnown); Assert.Equal(4, result.Width); Assert.Equal(3, result.Height);
            Assert.True(result.IsFrameCountKnown); Assert.Equal(pages, result.FrameCount);
            Assert.True(result.IsPixelFormatKnown); Assert.Equal(8, result.BitDepth); Assert.Equal(3, result.ChannelCount);
            Assert.False(result.IsMetadataSizeKnown); Assert.Equal(0, result.MetadataBytes);
        }

        private static void AssertUnknownIcc(ImageIdentifyResult result)
        {
            Assert.False(result.IsIccProfileSizeKnown); Assert.Equal(0, result.IccProfileBytes);
            Assert.False(result.IsMetadataSizeKnown);
        }

        private static void AssertStrictRejected(byte[] data)
        {
            using (var stream = new MemoryStream(data))
                Assert.Contains("ICC", Assert.Throws<InvalidDataException>(() => Codec.Identify(stream, Options(data.Length, long.MaxValue, true))).Message);
        }

        private static ImageDecodeOptions Options(int length, long icc, bool strict)
        {
            return new ImageDecodeOptions(length, 100, 100, 10000, 100, true, false, long.MaxValue, icc, false, strict);
        }

        private sealed class ShortReadStream : MemoryStream
        {
            public ShortReadStream(byte[] data) : base(data, false) { }
            public int BytesRead { get; private set; }
            public override bool CanSeek { get { return false; } }
            public override int Read(byte[] buffer, int offset, int count)
            {
                int read = base.Read(buffer, offset, Math.Min(count, 3)); BytesRead += read; return read;
            }
        }

        private sealed class Entry
        {
            public int Tag, Type;
            public ulong Count;
            public byte[] Value;
            public Entry(int tag, int type, ulong count, byte[] value) { Tag = tag; Type = type; Count = count; Value = value; }
        }

        private static Entry Profile(int length) { var bytes = new byte[length]; Array.Fill(bytes, (byte)255); return new Entry(34675, 7, (ulong)length, bytes); }
        private static Entry[] Page(params Entry[] metadata)
        {
            var entries = new List<Entry> { new Entry(256, 4, 1, new byte[] { 4, 0, 0, 0 }), new Entry(257, 4, 1, new byte[] { 3, 0, 0, 0 }),
                new Entry(258, 3, 1, new byte[] { 8, 0 }), new Entry(277, 3, 1, new byte[] { 3, 0 }) };
            entries.AddRange(metadata); return entries.ToArray();
        }

        // Structural directories deliberately make no claim about valid raster strips or ICC contents.
        private static byte[] Tiff(bool big, bool endian, params Entry[][] pages)
        {
            int header = big ? 16 : 8, count = big ? 8 : 2, slot = big ? 8 : 4, entry = big ? 20 : 12;
            int length = header;
            foreach (Entry[] page in pages) length += count + entry * page.Length + slot;
            int payload = length;
            foreach (Entry[] page in pages) foreach (Entry tag in page) if (tag.Value.Length > slot) length += tag.Value.Length;
            byte[] data = new byte[length]; data[0] = data[1] = endian ? (byte)'M' : (byte)'I';
            Write(data, 2, big ? 43UL : 42UL, 2, endian);
            if (big) Write(data, 4, 8, 2, endian);
            Write(data, big ? 8 : 4, (ulong)header, slot, endian);
            int directory = header;
            for (int p = 0; p < pages.Length; ++p)
            {
                Write(data, directory, (ulong)pages[p].Length, count, endian);
                int at = directory + count;
                foreach (Entry tag in pages[p])
                {
                    Write(data, at, (ulong)tag.Tag, 2, endian); Write(data, at + 2, (ulong)tag.Type, 2, endian);
                    Write(data, at + 4, tag.Count, big ? 8 : 4, endian);
                    int value = at + (big ? 12 : 8);
                    if (tag.Value.Length > slot) { Write(data, value, (ulong)payload, slot, endian); value = payload; payload += tag.Value.Length; }
                    Array.Copy(tag.Value, 0, data, value, tag.Value.Length);
                    // Only the scalar SHORT/LONG fixture values need endian conversion; opaque ICC bytes never do.
                    if (endian && tag.Type != 7) Array.Reverse(data, value, tag.Value.Length);
                    at += entry;
                }
                directory = at + slot;
                Write(data, at, p + 1 < pages.Length ? (ulong)directory : 0, slot, endian);
            }
            return data;
        }

        private static void Write(byte[] data, int offset, ulong value, int count, bool endian)
        {
            for (int i = 0; i < count; ++i) data[offset + (endian ? count - 1 - i : i)] = (byte)(value >> (i * 8));
        }
    }
}
