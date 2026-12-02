"""Check Fedora security CI isolation and actual remediated compile-graph parsing."""
import argparse
import ast
import copy
import json
from pathlib import Path
import re
import HostedFedora51Security as h
import Linux51Security as s


def workflow(text):
    s.require(re.search(r'^on:\n  workflow_dispatch:\n', text, re.M) and not re.search(r'(?m)^  (?:push|pull_request|workflow_call|workflow_run|schedule):|(?:contents|packages|id-token):\s*write|nuget\s+push|gh\s+release|^\s+(?:run-id|github-token):', text), 'Manual read-only workflow required')
    jobs = re.split(r'(?m)(?=^  (?:validate|produce|consume):$)', text)
    s.require(len(jobs) == 4 and all(re.search(r'(?m)^    runs-on: ubuntu-24\.04$', job) and 'fetch-depth: 0' in job and "if: github.repository == 'guojin-yan/OpenCV-CSharp-API'" in job for job in jobs[1:]), 'Three native x64 jobs with full source checkout required')
    s.require('Initialize-UpstreamMapSourceEvidence.ps1' in jobs[1] and 'Test-ProjectInvariants.ps1' in jobs[1] and jobs[1].index('Initialize-UpstreamMapSourceEvidence.ps1') < jobs[1].index('Test-ProjectInvariants.ps1'), 'Complete ordered invariant validation required')
    s.require('host-produce' in jobs[2] and 'if: always()' in jobs[2] and 'name: fedora-51-security-producer-x64' in jobs[2] and 'dotnet-version: |\n            10.0.401\n            9.0.316\n            8.0.423' in jobs[2], 'Actual native rebuild and failure artifacts required')
    s.require('needs: [validate, produce]' in jobs[3] and 'host-consume' in jobs[3] and '--input "$RUNNER_TEMP/fedora-security-input"' in jobs[3] and 'name: fedora-51-security-producer-x64' in jobs[3] and 'name: fedora-51-security-consumer-x64' in jobs[3] and 'if: always()' in jobs[3], 'Fresh same-run original-package consumer required')
    for action in re.findall(r'uses: ([^\s]+)', text):
        s.require(re.fullmatch(r'actions/(?:checkout|setup-dotnet|upload-artifact|download-artifact)@[0-9a-f]{40}', action), 'Pinned first-party actions required')


def initializer(text):
    s.require(text.startswith('#!/bin/sh\nset -eu\n') and 'test "$ID:$VERSION_ID" = fedora:44' in text and 'uname -m' in text, 'Exact Fedora x64 initialization required')
    s.require('dnf -y --setopt=install_weak_deps=False install ca-certificates python3 dotnet-sdk-8.0 dotnet-sdk-10.0' in text and 'gcc g++ cc c++ clang clang++ cmake ninja' in text and 'exit 9' in text, 'Compiler-free net8/net10 consumer required')
    s.require('python3 /kit/source/scripts/HostedFedora51Security.py consume --output /work' in text and not re.search(r'--nogpgcheck|sslverify=0|--no-check-certificate|curl\s+-k|LD_LIBRARY_PATH=', text), 'Signed normal-TLS DNF installation and readonly input kit required')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    text = (repo / h.WORKFLOW).read_text(encoding='utf-8-sig')
    shell = (repo / 'scripts/Initialize-HostedFedora51SecurityConsumer.sh').read_text(encoding='utf-8-sig')
    target = next(t for t in s.read(repo / 'packaging/runtime/runtime-lifecycle-refresh-matrix.json')['rids'] if t['rid'] == 'fedora.44-x64')
    s.require(h.RID == target['rid'] and h.IMAGE == target['producer']['containerImage'] == 'fedora:44@sha256:43b29f65a41eb9c35e1cd5323e3bdf3b655c2357a9f4f1ff2f9c2798e5045d80', 'Exact candidate Fedora image required')
    workflow(text)
    initializer(shell)
    for name in ['scripts/HostedFedora51Security.py', 'scripts/Collect-HostedFedora51SecurityBuild.py']:
        ast.parse((repo / name).read_text(encoding='utf-8-sig'))
    parent = s.unzip((repo / 'packaging/release/opencv-5.1.0-local-alpine-security/evidence.zip').read_bytes())
    build = json.loads(parent['build/build.json'])
    files = s.unzip(parent['build/build-inputs.zip'])
    h.validate_compile_graph(build, files)
    original_packages = s.unzip((repo / 'packaging/release/opencv-5.1.0-hosted-linux-arm64-security/evidence.zip').read_bytes())
    managed_paths = [r['path'] for r in json.loads(original_packages['package-entries/managed.json'])]
    h.validate_managed_libraries(managed_paths)
    rejected = 0
    def reject(action):
        nonlocal rejected
        try:
            action()
        except (ValueError, KeyError, AssertionError):
            rejected += 1
        else:
            raise ValueError('Invalid Fedora workflow or actual compile graph accepted')
    for before, after in [('contents: read', 'contents: write'), ('  workflow_dispatch:', '  push:\n  workflow_dispatch:'), ('ubuntu-24.04', 'ubuntu-24.04-arm'),
                          ('Test-ProjectInvariants.ps1', 'Test-Subset.ps1'), ('host-produce', 'skip-produce'), ('host-consume', 'skip-consume'),
                          ('if: always()', 'if: success()'), ('needs: [validate, produce]', 'needs: produce'), ('fetch-depth: 0', 'fetch-depth: 1'),
                          ('--input "$RUNNER_TEMP/fedora-security-input"', '--input "/old"'), ('10.0.401', '10.0.x'),
                          ('actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a', 'actions/upload-artifact@v7')]:
        reject(lambda before=before, after=after: workflow(text.replace(before, after)))
    reject(lambda: workflow(text.replace('          name: fedora-51-security-producer-x64\n          path:', '          run-id: 1\n          name: fedora-51-security-producer-x64\n          path:')))
    for before, after in [('set -eu', 'set -e'), ('test "$ID:$VERSION_ID" = fedora:44', 'true'), ('fedora:44', 'fedora:40'), ('gcc g++ cc c++ clang clang++ cmake ninja', 'gcc'),
                          ('dotnet-sdk-8.0 dotnet-sdk-10.0', 'dotnet-sdk-10.0'), ('dnf -y', 'dnf --nogpgcheck -y'), ('consume --output /work', 'replay --output /work')]:
        reject(lambda before=before, after=after: initializer(shell.replace(before, after)))
    for name, transform in [
        ('fixed/wire_format.cc', lambda b: b + b'\ninvalid'),
        ('fixed/extension_set_inl.h', lambda b: b + b'\ninvalid'),
        ('fixed/wire_format_lite.h', lambda b: b + b'\ninvalid'),
        ('objects/wire_format.cc.o', lambda b: b + b'corrupted'),
        ('tracking/extension_set.cc.deps.log', lambda b: b.replace(b'extension_set_inl.h', b'other_header.h')),
        ('tracking/dnn.commands.log', lambda b: b.replace(b'liblibprotobuf.a', b'libunfixed.a')),
        ('ctest.log', lambda b: b.replace(b'100% tests passed', b'99% tests passed')),
        ('source/upstream-refs.json', lambda b: b.replace(b'e4f78fbcf1a773fbed69e14500e8b734963eb585', b'0' * 40)),
    ]:
        changed = dict(files)
        changed[name] = transform(files[name])
        s.require(changed[name] != files[name], 'Actual compile-graph fixture did not change bytes')
        reject(lambda changed=changed: h.validate_compile_graph(build, changed))
    changed = copy.deepcopy(build)
    changed['fixedSourceCompiles'][0]['command'] += ' -DUNREVIEWED'
    reject(lambda: h.validate_compile_graph(changed, files))
    for altered_paths in [
        [n.replace('JYPPX.OpenCV.CSharp.API.dll', 'OpenCvSharp.dll') for n in managed_paths],
        [n for n in managed_paths if n != 'lib/net10.0/JYPPX.OpenCV.CSharp.API.dll'],
        [n.replace('lib/net10.0/', 'lib/net11.0/') for n in managed_paths],
        managed_paths + ['lib/net10.0/Unexpected.dll'],
    ]:
        reject(lambda altered_paths=altered_paths: h.validate_managed_libraries(altered_paths))
    print(f'HOSTED_FEDORA_51_SECURITY_WORKFLOW_OK archived_graph_fixture_objects=42 fixed_source_compiles=3 rejected={rejected} hosted_execution_claimed=false')


if __name__ == '__main__':
    main()
