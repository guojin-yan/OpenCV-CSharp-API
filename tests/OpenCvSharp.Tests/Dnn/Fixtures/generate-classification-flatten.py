"""Generate a weight-free Apache-2.0 ONNX Flatten fixture without converter dependencies."""
import argparse, base64, hashlib
from pathlib import Path

def varint(value):
    result = bytearray()
    while value > 127:
        result.append((value & 127) | 128)
        value >>= 7
    result.append(value)
    return bytes(result)

def integer(field, value): return varint(field << 3) + varint(value)
def data(field, value):
    if isinstance(value, str): value = value.encode('utf-8')
    return varint((field << 3) | 2) + varint(len(value)) + value

def tensor(name, dimensions):
    shape = b''.join(data(1, data(2, d) if isinstance(d, str) else integer(1, d)) for d in dimensions)
    return data(1, name) + data(2, data(1, integer(1, 1) + data(2, shape)))

def generate():
    axis = data(1, 'axis') + integer(3, 1) + integer(20, 2)
    node = data(1, 'input') + data(2, 'scores') + data(3, 'flatten') + data(4, 'Flatten') + data(5, axis)
    graph = data(1, node) + data(2, 'classification-flatten')
    graph += data(11, tensor('input', ['batch', 1, 1, 3]))
    graph += data(12, tensor('scores', ['batch', 3]))
    return integer(1, 7) + data(2, 'OpenCV-CSharp-API deterministic tests') + data(7, graph) + data(8, integer(2, 13))

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    model = generate()
    args.output.write_text(base64.b64encode(model).decode() + '\n', encoding='ascii')
    print('CLASSIFICATION_FIXTURE bytes=' + str(len(model)) + ' sha256=' + hashlib.sha256(model).hexdigest())
