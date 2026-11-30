using System;
using System.IO;
using System.Diagnostics;
using System.Linq;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using JYPPX.OpenCvSharp;
using JYPPX.OpenCvSharp.Core;
using JYPPX.OpenCvSharp.Dnn;
using JYPPX.OpenCvSharp.VideoIO;
using Codec = JYPPX.OpenCvSharp.ImgCodecs.Cv2;

internal static class Program
{
    private const string ModelSha256 = "326793cdb2fc2da739a715c3f3ff71d09779b389ad29e56bbfccc4313e900744";
    private const string ModelBase64 = "CAgSEU9wZW5DVi1DU2hhcnAtQVBJOngKIwoFaW5wdXQSBm91dHB1dBoIaWRlbnRpdHkiCElkZW50aXR5Eg5pZGVudGl0eV9ncmFwaFofCgVpbnB1dBIWChQIARIQCgIIAQoCCAEKAggCCgIIAmIgCgZvdXRwdXQSFgoUCAESEAoCCAEKAggBCgIIAgoCCAJCAhAN";

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    private static int Main(string[] args)
    {
        try
        {
            Require(args.Length == 3 && args[0] == "full" && args[2] == "managed", "Expected profile, output directory and mode.");
            Require(OperatingSystem.IsWindows() && RuntimeInformation.ProcessArchitecture == Architecture.X86 && RuntimeInformation.OSArchitecture == Architecture.X64 && IntPtr.Size == 4, "Expected a 32-bit x86 process on Windows x64.");
            bool aot = false;
            CheckWow64();
            Require(RuntimeFeature.IsDynamicCodeSupported == !aot && RuntimeFeature.IsDynamicCodeCompiled == !aot, "Unexpected JIT/AOT mode.");
            string outputDirectory = Path.GetFullPath(args[1]);
            Directory.CreateDirectory(outputDirectory);
            OpenCvSharpBuildInfo.VerifyNativeRuntimeCompatibility();
            Require(OpenCvSharpBuildInfo.OpenCvVersion == "5.1.0" && OpenCvSharpBuildInfo.NuGetPackageVersion == "5.1.0" &&
                OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion() == 1, "Wrong managed/native package version.");
            Require(!aot || Environment.Version.ToString() == "10.0.15", "Wrong compiled AOT runtime version.");
            Console.WriteLine("HOSTED_WINDOWS_X86_51_SMOKE_START");
            Console.WriteLine("architecture=" + RuntimeInformation.ProcessArchitecture);
            Console.WriteLine("profile=" + args[0]);
            Console.WriteLine("openCvVersion=" + OpenCvSharpBuildInfo.OpenCvVersion);
            Console.WriteLine("managedPackageVersion=" + OpenCvSharpBuildInfo.NuGetPackageVersion);
            Console.WriteLine("nativeAbi=" + OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion());
            Console.WriteLine("runtimeVersion=" + Environment.Version);
            Console.WriteLine("mode=" + args[2]);
            Console.WriteLine("dynamicCodeSupported=" + RuntimeFeature.IsDynamicCodeSupported.ToString().ToLowerInvariant());
            Console.WriteLine("dynamicCodeCompiled=" + RuntimeFeature.IsDynamicCodeCompiled.ToString().ToLowerInvariant());
            using (var source = new Mat(2, 2, MatType.CV_8UC1, new Scalar(7)))
            using (var blurred = new Mat())
            {
                JYPPX.OpenCvSharp.ImgProc.Cv2.Blur(source, blurred, new Size(1, 1));
                byte[] encoded = Codec.ImEncode(".png", blurred);
                using Mat decoded = Codec.ImDecode(encoded, JYPPX.OpenCvSharp.ImgCodecs.ImreadModes.Grayscale);
                Require(encoded.Length == 71 && decoded.Rows == 2 && decoded.Cols == 2 &&
                    decoded.AsReadOnlySpan<byte>().SequenceEqual(source.AsReadOnlySpan<byte>()), "PNG pixels changed.");
                File.WriteAllBytes(Path.Combine(outputDirectory, "two-pixels.png"), encoded);
                Console.WriteLine("pngBytes=" + encoded.Length);
                Console.WriteLine("pngSha256=" + Convert.ToHexString(SHA256.HashData(encoded)).ToLowerInvariant());
                Console.WriteLine("pngPixelsExact=true");
            }
            CheckVideo(Path.Combine(outputDirectory, "three-frames.avi"));
            CheckDnn(args[0]);
            using Process current = Process.GetCurrentProcess();
            string[] loaded = current.Modules.Cast<ProcessModule>().Select(module => module.FileName).ToArray();
            string[] paths = loaded.Where(path => Path.GetFileName(path).StartsWith("opencv_", StringComparison.OrdinalIgnoreCase) || Path.GetFileName(path).Equals("JYPPX.OpenCV.Native.dll", StringComparison.OrdinalIgnoreCase))
                .Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(path => path, StringComparer.Ordinal).ToArray();
            Require(paths.Length == (args[0] == "full" ? 18 : 7), "Wrong loaded native module closure.");
            foreach (string path in paths)
            {
                Require(string.Equals(Path.GetDirectoryName(path), AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar), StringComparison.OrdinalIgnoreCase), "Native library loaded outside application directory.");
                Console.WriteLine("nativeLoaded=" + path);
            }
            bool clr = loaded.Any(path => new[] { "coreclr.dll", "clrjit.dll", "hostfxr.dll" }.Contains(Path.GetFileName(path), StringComparer.OrdinalIgnoreCase));
            Require(clr == !aot, "Unexpected external CLR/JIT state.");
            Console.WriteLine("externalClrLoaded=" + clr.ToString().ToLowerInvariant());
            Console.WriteLine("HOSTED_WINDOWS_X86_51_SMOKE_OK");
            return 0;
        }
        catch (Exception exception)
        {
            Console.Error.WriteLine(exception);
            return 1;
        }
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsWow64Process2(IntPtr process, out ushort processMachine, out ushort nativeMachine);

    private static void CheckWow64()
    {
        using Process process = Process.GetCurrentProcess();
        Require(IsWow64Process2(process.Handle, out ushort target, out ushort host) && target == 0x014c && host == 0x8664,
            "Expected factual I386-on-AMD64 WoW64 execution.");
        Console.WriteLine("wow64=true");
        Console.WriteLine("pointerBits=32");
        Console.WriteLine("processMachine=0x014c");
        Console.WriteLine("nativeMachine=0x8664");
    }

    private static void CheckVideo(string path)
    {
        using (var writer = new VideoWriter())
        using (var frame = new Mat(24, 32, MatType.CV_8UC3))
        {
            Require(writer.Open(path, VideoCaptureAPIs.OpenCVMjpeg, VideoWriter.FourCC("MJPG"), 10, frame.Size, true) &&
                writer.GetBackendName() == "CV_MJPEG", "MJPG writer failed.");
            for (int index = 0; index < 3; index++)
            {
                frame.SetTo(new Scalar(20 + 10 * index, 60 + 10 * index, 120 + 10 * index));
                Require(writer.Write(frame), "MJPG frame write failed.");
            }
            writer.Release();
        }
        int count = 0;
        long checksum = 0;
        int maxError = 0;
        using (var capture = new VideoCapture())
        using (var frame = new Mat())
        {
            Require(capture.Open(path, VideoCaptureAPIs.OpenCVMjpeg) && capture.GetBackendName() == "CV_MJPEG", "MJPG reader failed.");
            while (capture.Read(frame))
            {
                Require(count < 3 && frame.Rows == 24 && frame.Cols == 32 && frame.Channels == 3, "Wrong frame shape/count.");
                ReadOnlySpan<byte> pixels = frame.AsReadOnlySpan<byte>();
                int[] colors = { 20 + 10 * count, 60 + 10 * count, 120 + 10 * count };
                for (int index = 0; index < pixels.Length; index++)
                {
                    checksum += pixels[index];
                    maxError = Math.Max(maxError, Math.Abs(pixels[index] - colors[index % 3]));
                }
                count++;
            }
            Require(count == 3 && !capture.Read(frame) && maxError <= 5, "Wrong MJPG pixels/EOF.");
        }
        Console.WriteLine("videoBackend=CV_MJPEG");
        Console.WriteLine("videoFrames=" + count);
        Console.WriteLine("videoChecksum=" + checksum);
        Console.WriteLine("videoMaxError=" + maxError);
        Console.WriteLine("videoEof=true");
        Console.WriteLine("videoSha256=" + Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path))).ToLowerInvariant());
    }

    private static void CheckDnn(string profile)
    {
        byte[] model = Convert.FromBase64String(ModelBase64);
        Require(model.Length == 147 && Convert.ToHexString(SHA256.HashData(model)).ToLowerInvariant() == ModelSha256, "Wrong ONNX fixture.");
        Console.WriteLine("modelSha256=" + ModelSha256);
        if (profile == "mini")
        {
            try
            {
                using var unexpected = Net.ReadNetFromOnnx(model, DnnEngine.Classic);
                throw new InvalidOperationException("Mini unexpectedly loaded an ONNX network.");
            }
            catch (EntryPointNotFoundException exception) when (exception.Message.Contains("jyppx_ocv_dnn_read_net_from_onnx_buffer", StringComparison.Ordinal))
            {
                Console.WriteLine("dnn=entrypoint-absent");
                Console.WriteLine("dnnInferenceCount=0");
                return;
            }
        }
        using var net = Net.ReadNetFromOnnx(model, DnnEngine.Classic);
        net.SetPreferableBackend(DnnBackend.OpenCV).SetPreferableTarget(DnnTarget.Cpu);
        Require(net.GetUnconnectedOutLayersNames().SequenceEqual(new[] { "output" }), "Wrong named output.");
        foreach (float[] input in new[] { new[] { 1F, 2F, 3F, 4F }, new[] { -4F, -3F, -2F, -1F } })
        {
            using var image = new Mat(2, 2, MatType.CV_32FC1);
            image.CopyFrom<float>(input);
            using Mat blob = JYPPX.OpenCvSharp.Dnn.Cv2.BlobFromImage(image, new Image2BlobParams());
            net.SetInput(blob, "input");
            using Mat result = net.Forward("output");
            Require(result.ToArray<float>().SequenceEqual(input), "Wrong named ONNX output values.");
        }
        Console.WriteLine("dnn=OpenCV-CPU-identity-values-exact");
        Console.WriteLine("dnnInferenceCount=2");
    }
}
