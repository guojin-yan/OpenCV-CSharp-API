"""Check Android preview boundaries and reject false package/runtime results."""
import argparse
from copy import deepcopy
from pathlib import Path
import struct

import Android51Preview as a
import Android51Elf as e


def workflow(value):
    block = value.split('  produce-android:\n', 1)[1].split('\n  produce-windows:\n', 1)[0]
    a.s.require('runner.' not in block.split('    steps:', 1)[0], 'Runner context is only available after job setup')
    for token in ['fetch-depth: 0', 'timeout-minutes: 150', '        env:\n          DOTNET_INSTALL_DIR: ${{ runner.temp }}/android-dotnet',
                  "(dotnet --version).Trim() -cne '10.0.401'", a.NDK, a.OPENCV, a.CONTRIB,
                  '& timeout 20m $sdkManager --install "ndk;$ndkVersion"',
                  "if ($LASTEXITCODE -ne 0) { throw 'Pinned Android NDK installation failed.' }",
                  'dotnet workload install android --skip-manifest-update',
                  'Android51Preview.py build', 'Android51Preview.py apk', 'Android51Preview.py emulator',
                  "image='system-images;android-35;default;x86_64'", 'timeout 3m "$adb" wait-for-device',
                  "image='system-images;android-29;default;x86'",
                  "(inputs.rid == 'android-x64' || inputs.rid == 'android-x86') && inputs.opencv_version == '5.1.0'",
                  "'${{ inputs.rid }}' -in @('android-x64', 'android-x86')",
                  "if { [ '${{ matrix.rid }}' = 'android-x64' ] || [ '${{ matrix.rid }}' = 'android-x86' ]; }",
                  'if: ${{ always() && inputs.rid == matrix.rid && inputs.runtime_profile == matrix.profile }}']:
        a.s.require(token in block, 'Android preview boundary missing: ' + token)
    a.s.require(block.count('if: ${{ always() &&') == 2, 'Both failed Android artifacts must be retained')
    a.s.require(block.count("--rid '${{ matrix.rid }}'") == 3, 'All Android collector phases must receive the selected RID')
    a.s.require(value.count('            10.0.401\n') == 5 and '            10.0.x\n' not in value,
                'All runtime-input SDK setup blocks must use the exact reviewed SDK')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--repository-root', type=Path, required=True)
    repo = parser.parse_args().repository_root.resolve()
    raw = (repo / '.github/workflows/runtime-input.yml').read_text(encoding='utf-8-sig')
    workflow(raw)
    project = (repo / 'samples/AndroidSmoke/AndroidSmoke.csproj').read_text(encoding='utf-8-sig')
    a.s.require('<AndroidStripNativeLibraries>false</AndroidStripNativeLibraries>' in project,
                'The audited sample must preserve original native package bytes')
    rejected = 0

    def reject(function, *args):
        nonlocal rejected
        try:
            function(*args)
        except (ValueError, KeyError, IndexError):
            rejected += 1
        else:
            raise AssertionError('Accepted an invalid Android preview fixture: ' + function.__name__)

    for before, after in [(a.OPENCV, '0'*40), (a.CONTRIB, '0'*40), ('    steps:\n', '    env:\n      DOTNET_INSTALL_DIR: ${{ runner.temp }}/android-dotnet\n    steps:\n'),
                          ('fetch-depth: 0', 'fetch-depth: 1'), ('10.0.401', '10.0.x'), ('Android51Preview.py apk', 'echo apk'),
                          ('Android51Preview.py build', 'echo build'), ('Android51Preview.py emulator', 'echo emulator'),
                          ('always() && ', ''), ('timeout 3m', 'timeout 30m'),
                          ('--skip-manifest-update', '--ignore-failed-sources'),
                          ('& timeout 20m $sdkManager --install "ndk;$ndkVersion"', 'echo unpinned-ndk'),
                          ("if ($LASTEXITCODE -ne 0) { throw 'Pinned Android NDK installation failed.' }", ''),
                          ('system-images;android-29;default;x86', 'system-images;android-29;default;x86_64'),
                          ("--rid '${{ matrix.rid }}'", '--rid android-x64'),
                          ("'${{ inputs.rid }}' -in @('android-x64', 'android-x86')", "'${{ inputs.rid }}' -eq 'android-x64'")]:
        a.s.require(before in raw, 'Workflow mutation no longer matches its source: ' + before)
        try:
            reject(workflow, raw.replace(before, after))
        except AssertionError as error:
            raise AssertionError('Workflow mutation was accepted: ' + before) from error
    # The result checker rejects version, ABI, pixel and installed-loader drift.
    for rid, profile, count in [(r,p,n) for r in ['android-x64','android-x86'] for p,n in [('full',18),('mini',7)]]:
        spec = e.target(rid)
        prefix = '/data/app/test/lib/' + spec['abi'] + '/'
        paths = [prefix + 'libJYPPX.OpenCV.Native.so']
        paths += [prefix + 'libopencv_' + str(i) + '.so' for i in range(count-2)]
        paths += [prefix + 'libopencv_' + ('dnn' if profile == 'full' else 'core') + '.so']
        value = dict(version='5.1.0', nativeAbi=1, sum=448, pngPixels=64, nativePaths=paths)
        a.validate_application(value, profile, rid)
        for key, replacement in [('version', '5.0.0'), ('nativeAbi', 2), ('sum', 0), ('pngPixels', 63),
                                 ('nativePaths', paths[:-1]), ('nativePaths', paths + paths[:1]),
                                 ('nativePaths', [p.replace('/data/app/', '/producer/') for p in paths])]:
            changed = deepcopy(value)
            changed[key] = replacement
            reject(a.validate_application, changed, profile, rid)
        changed = deepcopy(value)
        changed['nativePaths'] = [p.replace('/lib/'+spec['abi']+'/', '/lib/arm64-v8a/') for p in paths]
        reject(a.validate_application, changed, profile, rid)
        # Different architectures, transformed APK bytes, missing libraries and
        # wrong profile payloads cannot satisfy the package-to-APK check.
        elf = bytearray(64)
        elf[:6] = b'\x7fELF'+bytes([spec['elfClass'],1])
        struct.pack_into('<HHI', elf, 16, 3, spec['machine'], 1)
        names = [Path(p).name for p in paths]
        package = {'runtimes/'+rid+'/native/' + n: bytes(elf) for n in names}
        native_prefix = 'lib/' + spec['abi'] + '/'
        apk = {native_prefix + n: bytes(elf) for n in names}
        a.validate_package_apk(package, apk, profile, rid)
        changed = dict(apk)
        changed[native_prefix + names[0]] = bytes(elf) + b'transformed'
        reject(a.validate_package_apk, package, changed, profile, rid)
        changed = dict(apk)
        del changed[native_prefix + names[0]]
        reject(a.validate_package_apk, package, changed, profile, rid)
        bad_elf = bytearray(elf)
        struct.pack_into('<H', bad_elf, 18, 183)
        changed = {n: bytes(bad_elf) for n in package}
        reject(a.validate_package_apk, changed, apk, profile, rid)
        reject(a.validate_package_apk, package, apk, 'mini' if profile == 'full' else 'full', rid)
    for rid in ['android-x64','android-x86']:
        spec = e.target(rid)
        a.s.require(a.probe_command(rid) == 'set -eu; ulimit -v '+str(spec['addressSpaceLimitKiB'])+'; ulimit -t 10; exec /data/local/tmp/opencv51-probe', 'Bounded target probe command differs')
        a.s.require(all(v is False for v in a.scope_limits(rid).values()), 'Collector must not promote pending coverage')
    reject(e.target, 'android-arm64')
    for pattern, value in [(rb'ANDROID_PNG ([^\r\n]+)', b'pixels'),
                           (rb'ANDROID_EVIDENCE (\{[^\r\n]+\})', b'{"sum":448}')]:
        prefix = b'ANDROID_PNG ' if value == b'pixels' else b'ANDROID_EVIDENCE '
        line = prefix + value + b'\n'
        a.s.require(a.log_value(pattern, line) == a.log_value(pattern, line*2) == value,
                    'Identical repeated Android log evidence differs')
        reject(a.log_value, pattern, b'')
        conflict = b'other' if value == b'pixels' else b'{"sum":447}'
        reject(a.log_value, pattern, line + prefix + conflict + b'\n')
    print('ANDROID_51_PREVIEW_WORKFLOW_OK sdk_blocks=5 semantic_rejections=' + str(rejected) +
          ' actual_emulator_execution_required=true')


if __name__ == '__main__':
    main()
