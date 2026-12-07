"""Reject wrong ARM64 build/APK bytes and accidental device success claims."""
import argparse
from pathlib import Path
import struct

import Android51Arm64Build as a


def workflow(text):
    block = text.split('  produce-android:\n', 1)[1].split('\n  produce-windows:\n', 1)[0]
    for token in [
        "if: ${{ inputs.rid == matrix.rid && inputs.runtime_profile == matrix.profile && matrix.rid == 'android-arm64' && inputs.opencv_version == '5.1.0' }}",
        'Android51Arm64Build.py build --repository "$GITHUB_WORKSPACE" --profile',
        "if ('${{ inputs.rid }}' -eq 'android-arm64' -and '${{ inputs.opencv_version }}' -eq '5.1.0')",
        'Android51Arm64Build.py apk --repository $env:GITHUB_WORKSPACE --profile',
        "if ($LASTEXITCODE -ne 0) { throw 'Android ARM64 package-to-APK byte audit failed.' }",
        "if: ${{ inputs.rid == matrix.rid && inputs.runtime_profile == matrix.profile && (matrix.rid == 'android-x64' || matrix.rid == 'android-x86') }}",
        'name: android-proof-${{ matrix.rid }}-${{ matrix.profile }}',
    ]:
        a.s.require(token in block, 'ARM64 cross-build workflow boundary missing: ' + token)
    build = block.index('Android51Arm64Build.py build')
    package = block.index('- name: Build same-run managed and Android runtime packages')
    apk = block.index('Android51Arm64Build.py apk')
    emulator = block.index('- name: Run Android emulator loading smoke')
    a.s.require(build < package < apk < emulator and block.count('Android51Arm64Build.py') == 2,
                'ARM64 build/package/APK phase order differs')
    a.s.require(block.count('if: ${{ always() &&') == 2, 'Failed ARM64 inputs must remain retained')


def image(kind=3, machine=183, version=1, elf_class=2):
    raw = bytearray(64)
    raw[:6] = b'\x7fELF' + bytes([elf_class, 1])
    struct.pack_into('<HHI', raw, 16, kind, machine, version)
    return bytes(raw)


def archive(members):
    raw = b'!<arch>\n'
    for name, member in members:
        header = (name + '/').ljust(16) + '0'.ljust(12) + '0'.ljust(6) + '0'.ljust(6)
        header += '100644'.ljust(8) + str(len(member)).ljust(10) + '`\n'
        raw += header.encode() + member + (b'\n' if len(member) % 2 else b'')
    return raw


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    repo = parser.parse_args().repository_root.resolve()
    raw = (repo / '.github/workflows/runtime-input.yml').read_text(encoding='utf-8-sig')
    workflow(raw)
    rejected = 0

    def reject(function, *args):
        nonlocal rejected
        try:
            function(*args)
        except (ValueError, KeyError, IndexError, struct.error):
            rejected += 1
        else:
            raise AssertionError('Invalid ARM64 fixture was accepted: ' + function.__name__)

    for before, after in [
        ('Android51Arm64Build.py build', 'echo build'),
        ('Android51Arm64Build.py apk', 'echo apk'),
        ("matrix.rid == 'android-arm64' && inputs.opencv_version == '5.1.0'", "matrix.rid == 'android-arm64'"),
        ("'${{ inputs.rid }}' -eq 'android-arm64' -and '${{ inputs.opencv_version }}' -eq '5.1.0'", '1 -eq 1'),
        ("if ($LASTEXITCODE -ne 0) { throw 'Android ARM64 package-to-APK byte audit failed.' }", ''),
        ("(matrix.rid == 'android-x64' || matrix.rid == 'android-x86')", "(matrix.rid != '')"),
        ('always() && ', ''),
        ('name: android-proof-${{ matrix.rid }}-${{ matrix.profile }}', 'name: incomplete'),
    ]:
        a.s.require(before in raw, 'Workflow mutation source drifted')
        reject(workflow, raw.replace(before, after))
    a.s.require(a.elf(image(), a.RID) == 3, 'ARM64 shared-library fixture failed')
    for invalid in [image(machine=62), image(machine=3), image(elf_class=1), image(version=0), b'bad']:
        reject(a.elf, invalid, a.RID)
    for rid in ['android-arm', 'android-x64', 'android-x86', 'linux-arm64']:
        reject(a.target_spec, rid)
    members = [(str(index)+'.o', image(kind=1)) for index in range(42)]
    a.s.require(len(a.archive_objects(archive(members), a.RID)) == 42, 'Actual ARM64 object inventory failed')
    for invalid in [archive(members[:-1]), archive(members + members[:1]),
                    archive(members[:-1] + [('41.o', image(kind=1, machine=62))]),
                    archive(members[:-1] + [('41.o', image(kind=3))]), archive(members)[:-1]]:
        reject(a.archive_objects, invalid, a.RID)
    for profile, count in [('full', 18), ('mini', 7)]:
        names = ['libJYPPX.OpenCV.Native.so'] + ['libopencv_' + str(i) + '.so' for i in range(count-1)]
        package = {'runtimes/android-arm64/native/'+name: image() for name in names}
        apk = {'lib/arm64-v8a/'+name: image() for name in names}
        a.s.require(len(a.validate_package_apk(package, apk, profile, a.RID)) == count,
                    'Same-run ARM64 package/APK bytes failed')
        changed = dict(apk)
        changed['lib/arm64-v8a/'+names[0]] += b'transformed'
        reject(a.validate_package_apk, package, changed, profile, a.RID)
        changed = dict(apk)
        del changed['lib/arm64-v8a/'+names[0]]
        reject(a.validate_package_apk, package, changed, profile, a.RID)
        changed = {path.replace('arm64-v8a', 'x86_64'): data for path, data in apk.items()}
        reject(a.validate_package_apk, package, changed, profile, a.RID)
        changed = {path: image(machine=62) for path in package}
        reject(a.validate_package_apk, changed, apk, profile, a.RID)
        reject(a.validate_package_apk, package, apk, 'mini' if profile == 'full' else 'full', a.RID)
    a.s.require(all(value is False for value in a.scope_limits(a.RID).values()),
                'ARM64 cross-compilation cannot establish device execution')
    print('ANDROID_51_ARM64_BUILD_WORKFLOW_OK semantic_rejections=' + str(rejected) +
          ' device_execution_claimed=false actual_build_required=true')


if __name__ == '__main__':
    main()
