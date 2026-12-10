using System.Buffers.Binary;
using System.Text;

namespace DnnDiagnosticsProbe;

internal sealed class DiagnosticException : Exception
{
    internal string Code { get; }
    internal DiagnosticException(string code) : base(code) { Code = code; }
}

internal sealed class TensorFact
{
    public string Name { get; set; } = "";
    public int Dtype { get; set; }
    public bool ShapeKnown { get; set; }
    public long?[] Shape { get; set; } = Array.Empty<long?>();
}

internal sealed class QuantizationFact
{
    public string Node { get; set; } = "";
    public string Operation { get; set; } = "";
    public string State { get; set; } = "Declared";
    public string? Dtype { get; set; }
    public bool? Signed { get; set; }
    public float[]? Scales { get; set; }
    public long[]? ZeroPoints { get; set; }
    public int? Axis { get; set; }
    public string? AxisSource { get; set; }
    public bool AxisLengthValidated { get; set; }
    public string ScaleSource { get; set; } = "absent";
    public string ZeroPointSource { get; set; } = "absent";
    public string? UnknownReason { get; set; }
}

internal sealed class ModelMetadata
{
    public string InspectionScope { get; set; } = "top-level ONNX; scalar/one-dimensional float32 Q/DQ parameters; opset 13-18";
    public long OnnxOpset { get; set; }
    public TensorFact[] Inputs { get; set; } = Array.Empty<TensorFact>();
    public TensorFact[] Outputs { get; set; } = Array.Empty<TensorFact>();
    public QuantizationFact[] Quantization { get; set; } = Array.Empty<QuantizationFact>();
    public bool ExternalDataPresent { get; set; }
    public bool NestedGraphsPresent { get; set; }
    public bool UninspectedTensorStoragePresent { get; set; }
    public string[] DeclaredOperations { get; set; } = Array.Empty<string>();
}

/// <summary>Bounded, dependency-free metadata reader; it never reads external tensor files.</summary>
internal sealed class OnnxMetadata
{
    internal const int MaxModelBytes = 64 * 1024 * 1024;
    private int fieldsRemaining = 131072;
    private static readonly UTF8Encoding Utf8 = new(false, true);
    private sealed class Field
    {
        internal int Number, Wire;
        internal ulong Integer;
        internal ReadOnlyMemory<byte> Payload;
        internal ulong UInt() { Need(Wire == 0, "protobuf-wire-type"); return Integer; }
        internal ReadOnlyMemory<byte> Bytes() { Need(Wire == 2, "protobuf-wire-type"); return Payload; }
        internal string Text()
        {
            var bytes = Bytes(); Need(bytes.Length <= 4096, "protobuf-string-limit");
            try { return Utf8.GetString(bytes.Span); }
            catch (DecoderFallbackException) { throw new DiagnosticException("protobuf-invalid-utf8"); }
        }
    }
    private sealed class Initializer
    {
        internal string Name = "";
        internal int Dtype;
        internal long[] Shape = Array.Empty<long>();
        internal Field[] Fields = Array.Empty<Field>();
        internal bool External;
        internal int Count
        {
            get { long n = 1; foreach (long d in Shape) { Need(d > 0 && n <= 65536 / d, "quantization-parameter-limit"); n *= d; } return (int)n; }
        }
    }
    private sealed class Node
    {
        internal string Name = "", Op = "", Domain = "";
        internal string[] Inputs = Array.Empty<string>();
        internal string[] Outputs = Array.Empty<string>();
        internal int? Axis;
        internal bool Nested;
        internal bool TensorAttribute;
    }
    internal static void Need(bool value, string code) { if (!value) throw new DiagnosticException(code); }
    private static ulong Varint(ReadOnlySpan<byte> data, ref int position)
    {
        ulong value = 0;
        for (int i = 0; i < 10; i++)
        {
            Need(position < data.Length, "protobuf-truncated-varint"); byte b = data[position++];
            Need(i != 9 || b <= 1, "protobuf-varint-overflow"); value |= (ulong)(b & 127) << (7 * i);
            if (b < 128) return value;
        }
        throw new DiagnosticException("protobuf-varint-overflow");
    }
    private Field[] Message(ReadOnlyMemory<byte> memory)
    {
        var result = new List<Field>(); var bytes = memory.Span; int position = 0;
        while (position < bytes.Length)
        {
            Need(--fieldsRemaining >= 0, "protobuf-field-limit"); ulong key = Varint(bytes, ref position);
            Need(key >> 3 > 0 && key >> 3 <= 536870911, "protobuf-field-number");
            var field = new Field { Number = (int)(key >> 3), Wire = (int)(key & 7) };
            if (field.Wire == 0) field.Integer = Varint(bytes, ref position);
            else
            {
                ulong length = field.Wire == 1 ? 8UL : field.Wire == 5 ? 4UL : field.Wire == 2 ? Varint(bytes, ref position) : throw new DiagnosticException("protobuf-wire-type");
                Need(length <= (ulong)(bytes.Length - position), "protobuf-truncated-field");
                field.Payload = memory.Slice(position, (int)length); position += (int)length;
            }
            result.Add(field);
        }
        return result.ToArray();
    }
    private static Field? One(Field[] fields, int number, bool required = false)
    {
        Field? result = null;
        foreach (var f in fields.Where(f => f.Number == number)) { Need(result == null, "protobuf-duplicate-field"); result = f; }
        Need(!required || result != null, "protobuf-missing-field"); return result;
    }
    private static string Text(Field[] fields, int number, bool required = false) => One(fields, number, required)?.Text() ?? "";
    private static long[] Integers(Field[] fields, int number)
    {
        var result = new List<long>();
        foreach (var f in fields.Where(f => f.Number == number))
        {
            if (f.Wire == 0) result.Add(unchecked((long)f.Integer));
            else
            {
                var bytes = f.Bytes().Span; int p = 0;
                while (p < bytes.Length) { Need(result.Count < 65536, "quantization-parameter-limit"); result.Add(unchecked((long)Varint(bytes, ref p))); }
            }
            Need(result.Count <= 65536, "quantization-parameter-limit");
        }
        return result.ToArray();
    }
    private TensorFact TensorInfo(Field field)
    {
        var info = Message(field.Bytes()); var type = Message(One(info, 2, true)!.Bytes());
        var tensor = Message(One(type, 1, true)!.Bytes());
        var shapeField = One(tensor, 2);
        var shape = shapeField == null ? Array.Empty<Field>() : Message(shapeField.Bytes());
        var dimensions = new List<long?>();
        foreach (var f in shape.Where(f => f.Number == 1))
        {
            var d = Message(f.Bytes()); var size = One(d, 1); var symbolic = One(d, 2);
            Need(size == null || symbolic == null, "onnx-ambiguous-dimension");
            if (symbolic != null) _ = symbolic.Text();
            long? n = size == null ? null : unchecked((long)size.UInt());
            Need(n == null || n >= 0, "onnx-negative-dimension"); dimensions.Add(n);
        }
        Need(dimensions.Count <= 16, "onnx-rank-limit");
        ulong dtype = One(tensor, 1, true)!.UInt(); Need(dtype > 0 && dtype <= int.MaxValue, "onnx-dtype-range");
        return new TensorFact { Name = Text(info, 1, true), Dtype = (int)dtype, ShapeKnown = shapeField != null, Shape = dimensions.ToArray() };
    }
    private Initializer Tensor(Field field)
    {
        var fields = Message(field.Bytes()); ulong dtype = One(fields, 2, true)!.UInt();
        Need(dtype > 0 && dtype <= int.MaxValue, "onnx-dtype-range");
        return new Initializer { Name = Text(fields, 8, true), Dtype = (int)dtype, Shape = Integers(fields, 1), Fields = fields,
            External = fields.Any(f => f.Number == 13) || (One(fields, 14)?.UInt() ?? 0) != 0 };
    }
    private Node ReadNode(Field field)
    {
        var fields = Message(field.Bytes());
        var node = new Node { Name = Text(fields, 3), Op = Text(fields, 4, true), Domain = Text(fields, 7), Inputs = fields.Where(f => f.Number == 1).Select(f => f.Text()).ToArray(), Outputs = fields.Where(f => f.Number == 2).Select(f => f.Text()).ToArray() };
        foreach (var f in fields.Where(f => f.Number == 5))
        {
            var attribute = Message(f.Bytes()); node.Nested |= attribute.Any(a => a.Number == 6 || a.Number == 11);
            node.TensorAttribute |= attribute.Any(a => a.Number == 5 || a.Number == 10 || a.Number == 22 || a.Number == 23);
            if (Text(attribute, 1, true) != "axis") continue;
            Need(node.Axis == null && (One(attribute, 20)?.UInt() ?? 2) == 2, "onnx-invalid-axis");
            long axis = unchecked((long)One(attribute, 3, true)!.UInt());
            Need(axis >= int.MinValue && axis <= int.MaxValue, "onnx-invalid-axis"); node.Axis = (int)axis;
        }
        return node;
    }
    private static ReadOnlyMemory<byte> RawOrTyped(Initializer t, int typedField)
    {
        var raw = One(t.Fields, 9);
        Need(raw == null || !t.Fields.Any(f => f.Number == typedField), "onnx-ambiguous-tensor-data");
        Need(!t.Fields.Any(f => new[] { 4, 5, 6, 7, 10, 11 }.Contains(f.Number) && f.Number != typedField), "onnx-tensor-data-dtype-mismatch");
        return raw?.Bytes() ?? ReadOnlyMemory<byte>.Empty;
    }
    private static float[] Scales(Initializer t)
    {
        Need(t.Shape.Length <= 1, "quantization-parameter-rank"); int count = t.Count;
        var raw = RawOrTyped(t, 4); var result = new List<float>();
        if (One(t.Fields, 9) != null)
        {
            Need(raw.Length == checked(count * 4), "quantization-parameter-byte-length");
            for (int i = 0; i < count; i++) result.Add(BitConverter.Int32BitsToSingle(BinaryPrimitives.ReadInt32LittleEndian(raw.Span.Slice(i * 4, 4))));
        }
        else foreach (var f in t.Fields.Where(f => f.Number == 4))
        {
            Need(f.Wire == 2 || f.Wire == 5, "protobuf-wire-type"); var bytes = f.Payload.Span;
            Need(bytes.Length % 4 == 0 && result.Count + bytes.Length / 4 <= 65536, "quantization-parameter-byte-length");
            for (int i = 0; i < bytes.Length; i += 4) result.Add(BitConverter.Int32BitsToSingle(BinaryPrimitives.ReadInt32LittleEndian(bytes.Slice(i, 4))));
        }
        Need(result.Count == count && result.All(v => !float.IsNaN(v) && !float.IsInfinity(v) && v > 0), "quantization-invalid-scale");
        return result.ToArray();
    }
    private static long[] ZeroPoints(Initializer t)
    {
        Need(t.Shape.Length <= 1, "quantization-parameter-rank"); int count = t.Count;
        var raw = RawOrTyped(t, 5); long[] result;
        if (One(t.Fields, 9) != null)
        {
            int width = t.Dtype == 6 ? 4 : 1; Need(raw.Length == checked(count * width), "quantization-parameter-byte-length"); result = new long[count];
            for (int i = 0; i < count; i++) result[i] = t.Dtype == 6 ? BinaryPrimitives.ReadInt32LittleEndian(raw.Span.Slice(i * 4, 4)) : t.Dtype == 3 ? unchecked((sbyte)raw.Span[i]) : raw.Span[i];
        }
        else result = Integers(t.Fields, 5);
        long min = t.Dtype == 2 ? 0 : t.Dtype == 3 ? -128 : int.MinValue;
        long max = t.Dtype == 2 ? 255 : t.Dtype == 3 ? 127 : int.MaxValue;
        Need(result.Length == count && result.All(v => v >= min && v <= max), "quantization-invalid-zero-point"); return result;
    }
    private static QuantizationFact Quantization(Node node, Dictionary<string, Initializer> tensors, Dictionary<string, TensorFact> values, long opset)
    {
        var fact = new QuantizationFact { Node = node.Name, Operation = node.Op };
        Need(node.Inputs.Length >= 2 && node.Inputs.Length <= 3 && node.Outputs.Length == 1, "quantization-input-count");
        if (opset < 13 || opset > 18) { fact.UnknownReason = "quantization-opset-not-inspected"; return fact; }
        if (!tensors.TryGetValue(node.Inputs[1], out var scale)) { fact.UnknownReason = "scale-is-not-an-initializer"; return fact; }
        if (scale.External) { fact.UnknownReason = "external-initializer-not-read"; return fact; }
        if (scale.Dtype != 1) { fact.UnknownReason = "scale-dtype-not-inspected"; return fact; }
        fact.Scales = Scales(scale); fact.ScaleSource = "model";
        if (fact.Scales.Length > 1)
        {
            fact.Axis = node.Axis ?? 1; fact.AxisSource = node.Axis.HasValue ? "model" : "onnx-opset-axis-default";
            if (values.TryGetValue(node.Inputs[0], out var input) && input.ShapeKnown)
            {
                int axis = fact.Axis.Value; if (axis < 0) axis += input.Shape.Length;
                Need(axis >= 0 && axis < input.Shape.Length, "quantization-axis-range");
                if (input.Shape[axis].HasValue) { Need(input.Shape[axis] == fact.Scales.Length, "quantization-axis-length"); fact.AxisLengthValidated = true; }
            }
        }
        if (node.Inputs.Length == 2 || node.Inputs[2].Length == 0) { fact.UnknownReason = "zero-point-absent-no-default-invented"; return fact; }
        if (!tensors.TryGetValue(node.Inputs[2], out var zero)) { fact.ZeroPointSource = "unknown"; fact.UnknownReason = "zero-point-is-not-an-initializer"; return fact; }
        if (zero.External) { fact.ZeroPointSource = "unknown"; fact.UnknownReason = "external-initializer-not-read"; return fact; }
        Need(zero.Dtype == 2 || zero.Dtype == 3 || (node.Op == "DequantizeLinear" && zero.Dtype == 6), "quantization-zero-point-dtype");
        fact.ZeroPoints = ZeroPoints(zero); Need(fact.ZeroPoints.Length == fact.Scales.Length, "quantization-parameter-length-mismatch");
        string quantized = node.Op == "QuantizeLinear" ? node.Outputs[0] : node.Inputs[0];
        if (values.TryGetValue(quantized, out var declared)) Need(declared.Dtype == zero.Dtype, "quantization-tensor-dtype-mismatch");
        fact.ZeroPointSource = "model"; fact.Dtype = zero.Dtype == 2 ? "uint8" : zero.Dtype == 3 ? "int8" : "int32"; fact.Signed = zero.Dtype != 2;
        return fact;
    }
    internal static ModelMetadata Inspect(byte[] model)
    {
        Need(model.Length > 0 && model.Length <= MaxModelBytes, "model-byte-limit"); return new OnnxMetadata().Read(model);
    }
    private ModelMetadata Read(byte[] model)
    {
        var root = Message(model); Need((One(root, 1, true)!.UInt()) > 0, "onnx-invalid-ir-version");
        long? opset = null;
        foreach (var f in root.Where(f => f.Number == 8))
        {
            var item = Message(f.Bytes()); string domain = Text(item, 1);
            if (domain != "" && domain != "ai.onnx") continue;
            Need(!opset.HasValue, "onnx-duplicate-default-opset"); ulong n = One(item, 2, true)!.UInt(); Need(n > 0 && n <= long.MaxValue, "onnx-invalid-opset"); opset = (long)n;
        }
        Need(opset.HasValue, "onnx-missing-default-opset"); var graph = Message(One(root, 7, true)!.Bytes());
        var inputs = graph.Where(f => f.Number == 11).Select(TensorInfo).ToArray();
        var outputs = graph.Where(f => f.Number == 12).Select(TensorInfo).ToArray();
        Need(inputs.Length <= 64 && outputs.Length > 0 && outputs.Length <= 64, "onnx-io-limit");
        Need(inputs.Select(v => v.Name).Distinct(StringComparer.Ordinal).Count() == inputs.Length && outputs.Select(v => v.Name).Distinct(StringComparer.Ordinal).Count() == outputs.Length, "onnx-duplicate-io-name");
        var values = new Dictionary<string, TensorFact>(StringComparer.Ordinal);
        foreach (var v in inputs.Concat(outputs).Concat(graph.Where(f => f.Number == 13).Select(TensorInfo)))
        {
            Need(v.Name.Length > 0, "onnx-empty-tensor-name");
            if (values.TryGetValue(v.Name, out var old)) Need(old.Dtype == v.Dtype && old.ShapeKnown == v.ShapeKnown && old.Shape.SequenceEqual(v.Shape), "onnx-conflicting-value-info");
            else values.Add(v.Name, v);
        }
        var tensors = new Dictionary<string, Initializer>(StringComparer.Ordinal);
        foreach (var f in graph.Where(f => f.Number == 5))
        {
            var t = Tensor(f); Need(t.Name.Length > 0 && !tensors.ContainsKey(t.Name) && tensors.Count < 8192, "onnx-initializer-name"); tensors.Add(t.Name, t);
        }
        var nodes = graph.Where(f => f.Number == 1).Select(ReadNode).ToArray(); Need(nodes.Length <= 4096, "onnx-node-limit");
        return new ModelMetadata { OnnxOpset = opset!.Value, Inputs = inputs, Outputs = outputs,
            Quantization = nodes.Where(n => (n.Domain == "" || n.Domain == "ai.onnx") && (n.Op == "QuantizeLinear" || n.Op == "DequantizeLinear")).Select(n => Quantization(n, tensors, values, opset.Value)).ToArray(),
            ExternalDataPresent = tensors.Values.Any(t => t.External), NestedGraphsPresent = nodes.Any(n => n.Nested),
            UninspectedTensorStoragePresent = graph.Any(f => f.Number == 15) || nodes.Any(n => n.TensorAttribute),
            DeclaredOperations = nodes.Select(n => n.Domain.Length == 0 ? n.Op : n.Domain + ":" + n.Op).Distinct().OrderBy(n => n, StringComparer.Ordinal).ToArray() };
    }
}
