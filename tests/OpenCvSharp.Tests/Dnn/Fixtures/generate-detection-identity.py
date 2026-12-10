"""Generate a weight-free Apache-2.0 dynamic-batch ONNX Identity, without dependencies."""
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

def tensor(name):
    shape = b''.join(data(1, data(2, d) if isinstance(d, str) else integer(1, d)) for d in ['batch', 1, 4, 6])
    return data(1, name) + data(2, data(1, integer(1, 1) + data(2, shape)))

def generate():
    node = data(1, 'input') + data(2, 'detections') + data(3, 'identity') + data(4, 'Identity')
    graph = data(1, node) + data(2, 'detection-identity')
    graph += data(11, tensor('input')) + data(12, tensor('detections'))
    return integer(1, 7) + data(2, 'OpenCV-CSharp-API deterministic tests') + data(7, graph) + data(8, integer(2, 13))

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', type=Path, required=True)
    model = generate()
    parser.parse_args().output.write_text(base64.b64encode(model).decode() + '\n', encoding='ascii')
    print('DETECTION_FIXTURE bytes=' + str(len(model)) + ' sha256=' + hashlib.sha256(model).hexdigest())
