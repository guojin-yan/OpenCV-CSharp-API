"""Retain source, compiled archive member and link inputs from an actual fresh build."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def row(name, raw):
    return dict(path=name, bytes=len(raw), sha256=sha(raw))


def archive_members(raw):
    if raw[:8] != b'!<arch>\n':
        raise ValueError('Expected a static library archive')
    offset = 8
    result = []
    while offset < len(raw):
        header = raw[offset:offset + 60]
        if len(header) != 60 or header[-2:] != b'`\n':
            raise ValueError('Malformed archive member')
        size = int(header[48:58])
        payload = raw[offset + 60:offset + 60 + size]
        if len(payload) != size:
            raise ValueError('Truncated archive member')
        result.append(dict(name=header[:16].decode().strip(), bytes=size, sha256=sha(payload)))
        offset += 60 + size + (size % 2)
    if offset != len(raw):
        raise ValueError('Archive alignment differs')
    return result


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--build-output', type=Path, required=True)
    a = p.parse_args()
    output = a.build_output.resolve()
    record = json.loads((output/'build.json').read_bytes())
    plan = record['buildPlan']
    build, source = Path(plan['BuildDir']), Path(plan['Source'])
    target = output/'build-binding'
    if target.exists():
        raise ValueError('Preserve previous binding attempts')
    target.mkdir()
    windows = record['rid'] == 'win-x64'
    probe = json.loads((output/'libpng-probe/run.json').read_bytes())
    inputs = {
        'source/pngrutil.c': source/'3rdparty/libpng/pngrutil.c',
        'source/png.h': source/'3rdparty/libpng/png.h',
        'libpng.a': Path(probe['library']['path']),
        'zlib.a': Path(probe['zlibLibrary']['path']),
        'CMakeCache.txt': build/'CMakeCache.txt',
        'pngrutil.object': build/('3rdparty/libpng/libpng.dir/Release/pngrutil.obj' if windows else '3rdparty/libpng/CMakeFiles/libpng.dir/pngrutil.c.o'),
    }
    if windows:
        for relative in ['3rdparty/libpng/libpng.vcxproj', 'modules/imgcodecs/opencv_imgcodecs.vcxproj']:
            inputs[relative] = build/relative
        for folder in ['3rdparty/libpng/libpng.dir/Release', 'modules/imgcodecs/opencv_imgcodecs.dir/Release']:
            for f in (build/folder).rglob('*.tlog'):
                if f.is_file():
                    inputs[f.relative_to(build).as_posix()] = f
    else:
        inputs['build.ninja'] = build/'build.ninja'
        inputs['.ninja_log'] = build/'.ninja_log'
        if (build/'compile_commands.json').is_file():
            inputs['compile_commands.json'] = build/'compile_commands.json'
        commands = subprocess.check_output(['ninja', '-C', str(build), '-t', 'commands'], text=True)
        (target/'png-link-commands.txt').write_text('\n'.join(line for line in commands.splitlines()
            if 'pngrutil.c' in line or 'liblibpng.a' in line)+'\n', encoding='utf-8', newline='\n')
    source_raw = inputs['source/pngrutil.c'].read_bytes()
    if sha(source_raw.replace(b'\r\n', b'\n')) != '1a493c2e753105bf3a6532156427386cc90f1702db62d69b96b8d90b02a837fe':
        raise ValueError('Actual source lacks the reviewed fix')
    members = archive_members(inputs['libpng.a'].read_bytes())
    object_sha = sha(inputs['pngrutil.object'].read_bytes())
    if sum(m['sha256'] == object_sha for m in members) != 1:
        raise ValueError('Built pngrutil object is not an exact archive member')
    copied = []
    for name, path in sorted(inputs.items()):
        destination = target/name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, destination)
        copied.append(dict(**row(name, destination.read_bytes()), originalPath=str(path)))
    result = dict(schemaVersion=1, rid=record['rid'], files=copied, archiveMembers=members,
                  compiledObjectSha256=object_sha, exactArchiveMember=True,
                  sourceCanonicalSha256=sha(source_raw.replace(b'\r\n', b'\n')),
                  buildReceiptSha256=sha((output/'build.json').read_bytes()),
                  captureTool=row('scripts/Measure-LibPng51BuildBinding.py', Path(__file__).read_bytes()))
    (target/'binding.json').write_text(json.dumps(result, indent=2)+'\n', encoding='utf-8', newline='\n')
    print('LIBPNG_51_ACTUAL_BUILD_BINDING_OK rid='+record['rid']+' exact_archive_member=true', flush=True)


if __name__ == '__main__':
    main()
