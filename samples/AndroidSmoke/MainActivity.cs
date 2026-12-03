using Android.App;
using Android.OS;
using Android.Util;
using Android.Widget;
using System.Runtime.InteropServices;
using System.Text.Json;
using JYPPX.OpenCvSharp;
using JYPPX.OpenCvSharp.Core;
using CoreCv2 = JYPPX.OpenCvSharp.Core.Cv2;
using ImgCodecsCv2 = JYPPX.OpenCvSharp.ImgCodecs.Cv2;
using JYPPX.OpenCvSharp.ImgCodecs;

namespace JYPPX.OpenCvSharp.AndroidSmoke;

[Activity(
    Name = "io.github.guojinyan.opencvcsharp.smoke.MainActivity",
    Label = "OpenCV CSharp Smoke",
    MainLauncher = true,
    Exported = true)]
public sealed class MainActivity : Activity
{
    private const string LogTag = "OpenCvSharpSmoke";

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int LibraryCallback(IntPtr info, nuint size, IntPtr data);

    [DllImport("libdl.so", CallingConvention = CallingConvention.Cdecl)]
    private static extern int dl_iterate_phdr(LibraryCallback callback, IntPtr data);

    private static string[] LoadedOpenCvPaths()
    {
        var paths = new SortedSet<string>(StringComparer.Ordinal);
        LibraryCallback callback = (info, size, data) =>
        {
            // dlpi_name follows dlpi_addr in Android's dl_phdr_info on both ABIs.
            string? path = Marshal.PtrToStringUTF8(Marshal.ReadIntPtr(info, IntPtr.Size));
            if (path is not null && (path.EndsWith("/libJYPPX.OpenCV.Native.so", StringComparison.Ordinal) ||
                Path.GetFileName(path).StartsWith("libopencv_", StringComparison.Ordinal)))
                paths.Add(path);
            return 0;
        };
        if (dl_iterate_phdr(callback, IntPtr.Zero) != 0)
            throw new InvalidOperationException("Unable to enumerate loaded native libraries.");
        GC.KeepAlive(callback);
        return paths.ToArray();
    }

    protected override void OnCreate(Bundle? savedInstanceState)
    {
        base.OnCreate(savedInstanceState);

        string result;
        try
        {
            OpenCvSharpBuildInfo.VerifyNativeRuntimeCompatibility();
            using var image = new Mat(8, 8, MatType.CV_8UC1, new Scalar(7));
            var sum = CoreCv2.Sum(image);
            if (Math.Abs(sum.V0 - 448.0) >= 0.001)
                throw new InvalidOperationException($"Unexpected sum: {sum.V0}");
            byte[] png = ImgCodecsCv2.ImEncode(".png", image);
            using var decoded = ImgCodecsCv2.ImDecode(png, ImreadModes.Unchanged);
            if (decoded.Rows != 8 || decoded.Cols != 8 || decoded.Type != MatType.CV_8UC1)
                throw new InvalidOperationException("PNG roundtrip changed shape or type.");
            for (int row = 0; row < 8; row++)
                for (int col = 0; col < 8; col++)
                    if (decoded.GetValue<byte>(row, col) != 7)
                        throw new InvalidOperationException("PNG roundtrip changed a pixel.");
            foreach (string path in LoadedOpenCvPaths())
                Log.Info(LogTag, "ANDROID_NATIVE_PATH " + path);
            Log.Info(LogTag, "ANDROID_PNG " + Convert.ToBase64String(png));
            using var evidence = new MemoryStream();
            using (var json = new Utf8JsonWriter(evidence))
            {
                json.WriteStartObject();
                json.WriteString("version", OpenCvSharpBuildInfo.GetNativeOpenCvVersion());
                json.WriteNumber("nativeAbi", OpenCvSharpBuildInfo.GetLoadedNativeAbiVersion());
                json.WriteNumber("sum", sum.V0);
                json.WriteNumber("pngPixels", 64);
                json.WriteEndObject();
            }
            Log.Info(LogTag, "ANDROID_EVIDENCE " + System.Text.Encoding.UTF8.GetString(evidence.ToArray()));
            result = $"PASS version={OpenCvSharpBuildInfo.GetNativeOpenCvVersion()} sum={sum.V0:0}";
        }
        catch (Exception exception)
        {
            result = $"FAIL {exception.GetType().Name}: {exception.Message}";
        }

        Log.Info(LogTag, result);
        SetContentView(new TextView(this)
        {
            Text = result,
            TextSize = 18
        });
    }
}
