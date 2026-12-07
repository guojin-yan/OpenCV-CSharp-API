"""Build headless candidates from fresh same-run security inputs and consume originals."""
import argparse
import base64
import json
import os
from pathlib import Path
import platform
import re
import shutil
import ssl
import subprocess
import xml.etree.ElementTree as ET

import HostedLinux51Security as security_host
import Linux51Security as s

WORKFLOW = '.github/workflows/headless-51-preview.yml'
IMAGES = {
    'ubuntu22': 'ubuntu:22.04@sha256:0e0a0fc6d18feda9db1590da249ac93e8d5abfea8f4c3c0c849ce512b5ef8982',
    'ubuntu24': 'ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b',
    'debian12': 'debian:12@sha256:9344f8b8992482f80cba753f323adeaf17690076c095ccff6cc9536be98185dc',
}
LIMITS = dict.fromkeys(('publicationAllowed', 'activeIdentityPromoted', 'nativeAotValidated',
                       'cameraNetworkValidated', 'timedOutBackendRecoveryValidated',
                       'allRidsRemediated', 'completeThirdPartyReview', 'finalReleaseSbomApproved'), False)
GUI = re.compile(r'lib(?:gtk|gdk|Qt|X11|Xext|wayland|opencv_highgui)')
CONSUMER_FILES = ['scripts/HostedLinux51Headless.py', 'scripts/HostedLinux51Security.py',
                  'scripts/Linux51Security.py', s.CONTRACT,
                  'packaging/runtime/runtime-generic-linux-preview-matrix.json',
                  'tools/LinuxHeadlessPackageSmoke/Program.cs',
                  'tools/LinuxHeadlessPackageSmoke/consumer.csproj.in',
                  'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64']
INPUT_FILES = CONSUMER_FILES + [WORKFLOW, 'scripts/Build-Linux51HeadlessCandidate.py',
    'scripts/Initialize-HostedLinux51Security.sh', 'scripts/Initialize-HostedLinux51SecurityAot.sh',
    'scripts/Test-HostedLinux51HeadlessWorkflow.py', 'scripts/Test-HostedLinux51HeadlessWorkflow.ps1',
    'scripts/Audit-Linux51Runtime.py', 'scripts/Generate-NativeAbiManifest.ps1',
    'scripts/Test-NativeAbiExports.ps1', 'packaging/runtime/runtime-headless-profile-contract.json',
    'packaging/runtime/runtime-generic-linux-preview-matrix.json']


def invoke(args, prefix=None, cwd=None, timeout=600, env=None):
    command = [str(v) for v in args]
    try:
        result = subprocess.run(command, cwd=cwd, env=env, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        if prefix:
            Path(str(prefix)+'.stdout.log').write_bytes(error.stdout or b'')
            Path(str(prefix)+'.stderr.log').write_bytes(error.stderr or b'')
        raise
    if prefix:
        prefix.parent.mkdir(parents=True, exist_ok=True)
        Path(str(prefix)+'.stdout.log').write_bytes(result.stdout)
        Path(str(prefix)+'.stderr.log').write_bytes(result.stderr)
    s.require(result.returncode == 0, 'Command failed: '+command[0]+'\n'+
              (result.stdout+result.stderr).decode(errors='replace')[-5000:])
    return result.stdout


def source_inputs(repo):
    return [s.row((repo/name).read_bytes().replace(b'\r\n', b'\n'), name)
            for name in sorted(set(INPUT_FILES+s.TOOLS))]


def replace_once(text, before, after):
    s.require(text.count(before) == 1, 'Headless derivation input drift: '+before[:100])
    return text.replace(before, after)


def render_builder(repo):
    text = (repo/'scripts/Build-Linux51HeadlessCandidate.py').read_text(encoding='utf-8-sig')
    text = replace_once(text, '<Authors>JYPPX</Authors>', '''<Authors>JYPPX</Authors>
    <RepositoryType>git</RepositoryType><RepositoryUrl>https://github.com/guojin-yan/OpenCV-CSharp-API</RepositoryUrl>
    <RepositoryCommit>{commit}</RepositoryCommit><PublishRepositoryUrl>true</PublishRepositoryUrl>''')
    text = replace_once(text, 'Existing measured 17-module Ubuntu 22.04 install; only the selected 16/6 modules are staged. This is not a fresh minimal upstream build.',
                        'Fresh same-run official 17-module Full installation; the headless wrappers reuse its selected 16/6 installed modules. No independent minimal headless upstream build is claimed.')
    text = replace_once(text, 'Local non-publishable OpenCV 5.1 headless candidate',
                        'Hosted non-publishable OpenCV 5.1 headless candidate')
    compile(text, 'executed-headless-builder.py', 'exec')
    return text.encode('utf-8')


def bootstrap(repo, ca, phase):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.load_verify_locations(cadata=ca.decode('ascii'))
    s.require(context.cert_store_stats()['x509_ca'] > 0, 'Measured runner CA roots required')
    prefix = (repo/'scripts/Initialize-HostedLinux51SecurityAot.sh').read_bytes().replace(b'\r\n', b'\n')
    s.require(prefix.count(b'__AOT_CA_BUNDLE_BASE64__') == 1, 'HTTPS bootstrap source drift')
    prefix = prefix.replace(b'__AOT_CA_BUNDLE_BASE64__', base64.b64encode(ca))
    common = r'''
test "$(uname -m)" = x86_64
. /etc/os-release
export DEBIAN_FRONTEND=noninteractive
case "$ID:$VERSION_ID" in
  ubuntu:22.04) headless_icu=libicu70 ;;
  ubuntu:24.04) headless_icu=libicu74 ;;
  debian:12) headless_icu=libicu72 ;;
  *) exit 1 ;;
esac
apt-get -o Acquire::Retries=3 update
apt-get -o Acquire::Retries=3 install -y --no-install-recommends ca-certificates python3 tar gzip "$headless_icu" libunwind8 libgssapi-krb5-2 libstdc++6 zlib1g
'''
    if phase == 'produce':
        common += r'''
test "$ID:$VERSION_ID" = ubuntu:22.04
apt-get -o Acquire::Retries=3 install -y --no-install-recommends build-essential cmake ninja-build git libeigen3-dev nasm binutils
git config --global --add safe.directory /repository
python3 /repository/scripts/HostedLinux51Security.py install --repository /repository
export DOTNET_ROOT=/opt/dotnet
export PATH=/opt/dotnet:/opt/powershell:$PATH
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_MULTILEVEL_LOOKUP=0
python3 /repository/scripts/HostedLinux51Headless.py produce --repository /repository --output /work
'''
    else:
        s.require(phase == 'consume', 'Known bootstrap phase required')
        common += r'''
for headless_forbidden in gcc g++ clang clang++ cc c++ cmake ninja; do
  if command -v "$headless_forbidden"; then exit 9; fi
done
test ! -e /workspace
test ! -e /repository
test ! -e /repo-input
test ! -e /tmp/.X11-unix
if dpkg-query --show | awk '/^(libgtk|libgdk|libqt|libx11|libxext|libwayland)/ {found=1} END {exit !found}'; then exit 9; fi
cp -a /kit/tooling /consumer/tooling
cp -a /kit/packages /consumer/feed
cp /kit/producer.json /consumer/producer.json
cp /kit/probe /consumer/probe
cp /kit/probe.stdout.json /consumer/probe.stdout.json
python3 /consumer/tooling/scripts/HostedLinux51Security.py install --repository /consumer/tooling
export DOTNET_ROOT=/opt/dotnet
export PATH=/opt/dotnet:/opt/powershell:$PATH
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_MULTILEVEL_LOOKUP=0
python3 /consumer/tooling/scripts/HostedLinux51Headless.py consume --repository /consumer/tooling --output /consumer
'''
    return prefix+b'\n'+common.encode()


def metadata(raw):
    payload = s.unzip(raw)
    spec, = [ET.fromstring(b) for n,b in payload.items() if n.endswith('.nuspec')]
    nodes = {n.tag.rsplit('}', 1)[-1]: n for n in spec.iter()}
    return payload, nodes


def package_inventory(path, profile, context):
    raw = path.read_bytes()
    files, nodes = metadata(raw)
    identity = 'JYPPX.OpenCV.CSharp.API' if profile == 'managed' else (
        'JYPPX.OpenCV.runtime.linux-x64.preview'+('.mini' if profile == 'mini' else ''))
    version = '5.1.0' if profile == 'managed' else '5.1.0-headless.'+context['sourceCommit'][:7]
    s.require(nodes['id'].text == identity and nodes['version'].text == version and
              nodes['repository'].attrib == dict(type='git', url='https://github.com/guojin-yan/OpenCV-CSharp-API',
                                                commit=context['sourceCommit']), 'Exact package identity/source required')
    native = {Path(n).name:b for n,b in files.items() if n.startswith('runtimes/linux-x64/native/')}
    if profile != 'managed':
        s.require(len(native) == (49 if profile == 'full' else 19) and not any(GUI.search(n) for n in native),
                  'Headless native closure count/GUI payload differs')
        s.require(all(s.elf(b) == 3 for b in native.values()), 'Native x64 ELF shared objects required')
        provenance = json.loads(files['build/headless-candidate.json'])
        matrix = s.read(Path(__file__).resolve().parents[1]/'packaging/runtime/runtime-generic-linux-preview-matrix.json')
        modules, = [r['modules'] for r in matrix['profiles'] if r['name'] == profile]
        modules = [m for m in modules if m != 'highgui']
        names = {'libJYPPX.OpenCV.Native.so'} | {'libopencv_'+m+'.so'+suffix for m in modules for suffix in ['', '.501', '.5.1.0']}
        s.require(provenance['sourceBaseCommit'] == context['sourceCommit'] and provenance['publicationAllowed'] is False
                  and provenance['activeIdentityAdded'] is False and provenance['omittedModules'] == ['highgui'],
                  'Headless candidate provenance differs')
        s.require(provenance['profile'] == profile and provenance['modules'] == modules and set(native) == names
                  and provenance['nativeFiles'] == [s.row(b, n) for n,b in sorted(native.items())]
                  and provenance['abi']['generatedIndependently'] is True
                  and provenance['abi']['exportCount'] == (2669 if profile == 'full' else 527),
                  'Headless profile/native/independent ABI provenance differs')
    else:
        s.require(len([n for n in files if n.startswith('lib/') and n.endswith('/JYPPX.OpenCV.CSharp.API.dll')]) == 15,
                  'Fifteen managed frameworks required')
    return dict(**s.row(raw, path.name), id=identity, version=version, profile=profile), native


def validate_producer(root, context):
    record = s.read(root/'producer.json')
    s.require(record['status'] == 'verified-hosted-linux-headless-producer' and record['limits'] == LIMITS
              and record['sourceCommit'] == context['sourceCommit'] and record['runId'] == context['runId']
              and record['upstreamBuildProfile'] == 'full' and record['separateMinimalUpstreamBuild'] is False,
              'Matching same-run headless producer required')
    s.require({r['profile'] for r in record['packages']} == {'managed', 'full', 'mini'} and len(record['packages']) == 3,
              'Three original same-run packages required')
    s.require(record['nativeCtests'] == record['baseSecurityCtests'] == 6 and record['fixedProducerProbeCases'] == 18,
              'Complete headless/base CTests and actual-library probe required')
    for row in record['packages']:
        actual, _ = package_inventory(root/'packages'/row['path'], row['profile'], context)
        s.require(actual == row, 'Original headless package bytes differ')
    return record


def produce(repo, output):
    context = s.read(output/'context.json')
    retained = output/'retained'; retained.mkdir(exist_ok=True)
    base = output/'base'; base.mkdir()
    s.save(base/'context.json', context)
    original = base/'retained'
    try:
        security_host.produce(repo, base)
    finally:
        if original.exists():
            shutil.copytree(original, retained/'base')
    baseline = output/'baseline'; baseline.mkdir()
    base_record = s.read(original/'producer.json')
    s.save(baseline/'producer.json', base_record)
    for profile in ['full', 'mini']:
        directory = baseline/('nupkg-linux-x64-preview-'+profile); directory.mkdir()
        row, = [r for r in base_record['packages'] if r['profile'] == profile]
        shutil.copy2(original/row['path'], directory/Path(row['path']).name)
    build_record = s.read(base/'build/security-output/build.json')
    builder = retained/'executed-headless-builder.py'; builder.write_bytes(render_builder(repo))
    candidate = output/'candidate'
    try:
        invoke(['python3', builder, '--repo', repo, '--workspace', candidate,
                '--install', build_record['buildPlan']['InstallRoot'], '--baseline', baseline],
               retained/'headless-build', timeout=1800)
    finally:
        if (candidate/'output').exists():
            shutil.copytree(candidate/'output', retained/'headless')
    packages = retained/'packages'; packages.mkdir()
    managed, = [r for r in base_record['packages'] if r['profile'] == 'managed']
    shutil.copy2(original/managed['path'], packages/Path(managed['path']).name)
    for path in (candidate/'output/packages').glob('*.nupkg'):
        shutil.copy2(path, packages/path.name)
    rows, profiles = [], []
    full_runtime = s.unzip(next(packages.glob('JYPPX.OpenCV.runtime.linux-x64.preview.5.*.nupkg')).read_bytes())
    snapshot = s.unzip((original/'security/inputs.zip').read_bytes())
    s.require(full_runtime['runtimes/linux-x64/native/libopencv_dnn.so'] == snapshot['dnn/installed.so'],
              'Headless DNN differs from actual fixed Protobuf build')
    headless = s.read(candidate/'output/producer.json')
    for profile in ['managed', 'full', 'mini']:
        if profile == 'managed':
            path, = packages.glob('JYPPX.OpenCV.CSharp.API.*.nupkg')
        else:
            entry, = [v for v in headless['profiles'] if v['profile'] == profile]
            path = packages/Path(entry['package']['path']).name
            profiles.append(entry)
        row, _ = package_inventory(path, profile, context); rows.append(row)
    for name in sorted(set(INPUT_FILES)):
        path = retained/'executed'/name; path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes((repo/name).read_bytes())
    record = dict(status='verified-hosted-linux-headless-producer', sourceCommit=context['sourceCommit'],
                  runId=context['runId'], upstreamBuildProfile='full', separateMinimalUpstreamBuild=False,
                  sourceInputs=source_inputs(repo), packages=rows, profiles=profiles, nativeCtests=6,
                  baseSecurityCtests=6, fixedProducerProbeCases=18, limits=LIMITS)
    s.save(retained/'producer.json', record)
    validate_producer(retained, context)
    print('HOSTED_HEADLESS_51_PRODUCER_OK headless_ctests=6 base_ctests=6 producer_probe_cases=18 packages=3', flush=True)


def host(repo, output, phase, input_root=None, distro=None):
    s.require(platform.system() == 'Linux' and platform.machine() == 'x86_64'
              and os.environ.get('RUNNER_ARCH') == 'X64' and os.environ.get('RUNNER_OS') == 'Linux'
              and os.environ.get('GITHUB_ACTIONS') == 'true', 'Native hosted Linux x64 required')
    head = invoke(['git', '-C', repo, 'rev-parse', 'HEAD']).decode().strip()
    s.require(head == os.environ['GITHUB_SHA'] and not invoke(['git', '-C', repo, 'status', '--porcelain']).strip(),
              'Clean exact hosted source required')
    s.require(not output.exists(), 'Retain previous attempts; fresh output required')
    output.mkdir(parents=True)
    context = dict(sourceCommit=head, runId=os.environ['GITHUB_RUN_ID'], runner='Linux', runnerArch='X64',
                   distro=distro, image=IMAGES['ubuntu22'] if phase == 'produce' else IMAGES[distro])
    invoke(['docker', 'pull', '--platform', 'linux/amd64', context['image']], output/'image-pull')
    image, = json.loads(invoke(['docker', 'image', 'inspect', context['image']]))
    s.require(image['Architecture'] == 'amd64' and image['Os'] == 'linux' and
              context['image'].split('@')[0].split(':')[0]+'@'+context['image'].split('@')[1] in image['RepoDigests'],
              'Pinned native image identity differs')
    context.update(imageId=image['Id'], repoDigests=image['RepoDigests'])
    s.save(output/'context.json', context); s.save(output/'image.json', image)
    ca = Path('/etc/ssl/certs/ca-certificates.crt').read_bytes()
    init = bootstrap(repo, ca, phase)
    (output/'runner-ca.pem').write_bytes(ca); (output/'initialize.sh').write_bytes(init)
    name = 'headless-'+context['runId']+'-'+(distro or 'produce')
    volume = name+'-work'
    invoke(['docker', 'volume', 'create', volume], output/'volume')
    if phase == 'produce':
        (output/'retained').mkdir()
        for n in ['context.json', 'image.json', 'runner-ca.pem', 'initialize.sh']:
            shutil.copy2(output/n, output/'retained'/n)
        invoke(['docker', 'create', '--name', name, '--platform', 'linux/amd64', '--cpus', '4', '--memory', '6g',
                '-v', f'{repo}:/repository', '-v', f'{volume}:/work',
                '-v', f'{output}/initialize.sh:/initialize.sh:ro', context['image'], 'bash', '/initialize.sh'], output/'create')
        invoke(['docker', 'cp', output/'context.json', name+':/work/context.json'])
    else:
        record = validate_producer(input_root, context)
        kit = output/'kit'; (kit/'packages').mkdir(parents=True)
        for row in record['packages']:
            shutil.copy2(input_root/'packages'/row['path'], kit/'packages'/row['path'])
        shutil.copy2(input_root/'producer.json', kit/'producer.json')
        probe = s.unzip((input_root/'base/security/inputs.zip').read_bytes())
        (kit/'probe').write_bytes(probe['probe/probe'])
        (kit/'probe.stdout.json').write_bytes(probe['probe/probe.stdout.json'])
        for relative in CONSUMER_FILES:
            path = kit/'tooling'/relative; path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(repo/relative, path)
        invoke(['docker', 'create', '--name', name, '--platform', 'linux/amd64', '--cpus', '2', '--memory', '3g',
                '-v', f'{volume}:/consumer', '-v', f'{kit}:/kit:ro',
                '-v', f'{output}/initialize.sh:/initialize.sh:ro', context['image'],
                'bash', '-c', 'bash /initialize.sh && touch /consumer/ready && exec tail -f /dev/null'], output/'create')
    try:
        if phase == 'produce':
            invoke(['docker', 'start', '-a', name], output/'container', timeout=6900)
            state, = json.loads(invoke(['docker', 'inspect', name]))
            s.require(state['State']['ExitCode'] == 0 and not state['State']['OOMKilled'], 'Actual producer failed')
        else:
            invoke(['docker', 'start', name], output/'start')
            invoke(['docker', 'exec', name, 'bash', '-c',
                    'for i in $(seq 1 900); do test -f /consumer/ready && exit 0; kill -0 1 || exit 1; sleep 1; done; exit 1'],
                   output/'ready', timeout=910)
            (output/'before-disconnect-inspect.json').write_bytes(invoke(['docker', 'inspect', name]))
            invoke(['docker', 'network', 'disconnect', 'bridge', name], output/'disconnect')
            disconnected, = json.loads(invoke(['docker', 'inspect', name]))
            s.require(disconnected['NetworkSettings']['Networks'] == {} and disconnected['State']['Running'],
                      'Actual disconnected running consumer required')
            s.save(output/'disconnected-inspect.json', disconnected)
            invoke(['docker', 'exec', name, 'python3', '/consumer/tooling/scripts/HostedLinux51Headless.py',
                    'replay', '--repository', '/consumer/tooling', '--output', '/consumer'], output/'disconnected-replay', timeout=600)
            invoke(['docker', 'stop', name], output/'stop')
        (output/'container-inspect.json').write_bytes(invoke(['docker', 'inspect', name]))
    finally:
        inspection = subprocess.run(['docker', 'inspect', name], capture_output=True)
        (output/'final-container-inspect.json').write_bytes(inspection.stdout)
        if inspection.returncode == 0:
            state, = json.loads(inspection.stdout)
            if state['State']['Running']:
                stopped = subprocess.run(['docker', 'stop', '--time', '5', name], capture_output=True)
                (output/'cleanup-stop.stdout.log').write_bytes(stopped.stdout)
                (output/'cleanup-stop.stderr.log').write_bytes(stopped.stderr)
        result = subprocess.run(['docker', 'cp', name+(':/work/retained/.' if phase == 'produce' else ':/consumer/artifacts/.'),
                                 str(output/'retained' if phase == 'produce' else output/'artifacts')], capture_output=True)
        (output/'export.stdout.log').write_bytes(result.stdout)
        (output/'export.stderr.log').write_bytes(result.stderr)
        if phase == 'consume':
            logs = invoke(['docker', 'logs', name])
            (output/'container.log').write_bytes(logs)
    s.require(result.returncode == 0, 'Retained artifact export failed')
    if phase == 'produce':
        validate_producer(output/'retained', context)
    print('HOSTED_HEADLESS_51_'+phase.upper()+'_OK', flush=True)


def consume(repo, output):
    require_consumer_environment()
    artifacts = output/'artifacts'; artifacts.mkdir()
    record = s.read(output/'producer.json')
    context = {k:record[k] for k in ['sourceCommit', 'runId']}
    validate_producer(Path('/kit'), context)
    expected_sources = {r['path']: r for r in record['sourceInputs']}
    for name in CONSUMER_FILES:
        s.require(s.row((repo/name).read_bytes().replace(b'\r\n', b'\n'), name) == expected_sources[name],
                  'Consumer kit source differs from actual producer source')
    (artifacts/'os-release').write_bytes(Path('/etc/os-release').read_bytes())
    (artifacts/'mountinfo.log').write_bytes(Path('/proc/self/mountinfo').read_bytes())
    (artifacts/'package-inventory.log').write_bytes(invoke(['dpkg-query', '--show']))
    contract = s.read(repo/s.CONTRACT)
    s.require(invoke(['dotnet', '--version']).decode().strip() == contract['sdkVersion'], 'Exact SDK required')
    (artifacts/'toolchain.json').write_bytes(Path('/opt/linux-security-toolchain.json').read_bytes())
    (artifacts/'toolchain.log').write_bytes(invoke(['dotnet', '--info']))
    (output/'probe').chmod(0o755)
    run_probe(output, artifacts/'probe')
    program = render_consumer(repo)
    (artifacts/'executed-consumer.cs').write_bytes(program)
    runs = []
    for profile in ['full', 'mini']:
        package, = [r for r in record['packages'] if r['profile'] == profile]
        runtime_files = package_inventory(output/'feed'/package['path'], profile, context)[1]
        for tfm, runtime in contract['frameworks'].items():
            work = output/'runs'/(profile+'-'+tfm); work.mkdir(parents=True)
            results = artifacts/(profile+'-'+tfm); results.mkdir()
            cache = work/'cache'
            env = dict(os.environ, NUGET_PACKAGES=str(cache), DOTNET_CLI_TELEMETRY_OPTOUT='1',
                       DOTNET_NOLOGO='1', DOTNET_MULTILEVEL_LOOKUP='0')
            project = (repo/'tools/LinuxHeadlessPackageSmoke/consumer.csproj.in').read_text()
            project = project.replace('__TFM__', tfm).replace('__RUNTIME_VERSION__', runtime)
            project = project.replace('__RUNTIME_PACKAGE__', package['id']).replace('__CANDIDATE_VERSION__', package['version'])
            project = replace_once(project, '<SelfContained>false</SelfContained>',
                                   '<SelfContained>true</SelfContained>\n    <InvariantGlobalization>true</InvariantGlobalization>\n    <CheckEolTargetFramework>false</CheckEolTargetFramework>')
            (work/'Consumer.csproj').write_text(project, encoding='utf-8', newline='\n')
            (work/'NuGet.Config').write_text('<configuration><packageSources><clear/><add key="headless" value="/consumer/feed"/><add key="nuget.org" value="https://api.nuget.org/v3/index.json"/></packageSources></configuration>\n', encoding='utf-8')
            (work/'Program.cs').write_bytes(program)
            shutil.copy2(repo/'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64', work)
            for name in ['Consumer.csproj', 'NuGet.Config', 'Program.cs', 'identity-opset13.onnx.base64']:
                shutil.copy2(work/name, results/name)
            invoke(['dotnet', 'restore', 'Consumer.csproj', '--configfile', 'NuGet.Config', '--no-cache'],
                   results/'restore', cwd=work, env=env)
            shutil.copy2(work/'obj/project.assets.json', results/'project.assets.json')
            invoke(['dotnet', 'publish', 'Consumer.csproj', '--no-restore', '-c', 'Release', '-o', 'published'],
                   results/'publish', cwd=work, env=env)
            for phase in ['restore', 'publish']:
                raw = b''.join((results/(phase+suffix)).read_bytes() for suffix in ['.stdout.log', '.stderr.log'])
                s.require(not re.search(rb'\bwarning\s+(?:IL|NU|CS|NETSDK)\d+\s*:', raw, re.I),
                          'Unreviewed restore/publish warning')
            restored = work/'original-restored-packages'; restored.mkdir()
            for item in [r for r in record['packages'] if r['profile'] in ['managed', profile]]:
                cached = cache/item['id'].lower()/item['version']/(item['id'].lower()+'.'+item['version']+'.nupkg')
                s.require(cached.read_bytes() == (output/'feed'/item['path']).read_bytes(),
                          'Restored package bytes differ from same-run original')
                shutil.copy2(cached, restored/item['path'])
            for name, raw in runtime_files.items():
                s.require((work/'published'/name).read_bytes() == raw, 'Published native bytes differ: '+name)
            invoke([work/'published/Consumer', profile, results], results/'execute', cwd=work, env=env, timeout=60)
            result = s.read(results/'result.json')
            validate_result(result, profile, tfm, runtime, runtime_files)
            shutil.copytree(restored, results/'original-restored-packages')
            inventory = [s.file_row(p, work/'published') for p in sorted((work/'published').iterdir()) if p.is_file()]
            runs.append(dict(profile=profile, tfm=tfm, runtime=runtime, work=str(work),
                             published=inventory, result=s.file_row(results/'result.json', artifacts)))
            print('HOSTED_HEADLESS_51_CONSUMER_OK profile='+profile+' tfm='+tfm, flush=True)
    s.save(artifacts/'execution.json', dict(status='verified-hosted-headless-consumers',
           sourceCommit=context['sourceCommit'], runId=context['runId'], runs=runs,
           packages=record['packages'], sourceInputs=record['sourceInputs'], limits=LIMITS,
           compilerAbsent=True, producerPathsAbsent=True, loaderOverridesAbsent=True))


def replay(repo, output):
    require_consumer_environment()
    # The host records Docker network state before and after disconnection.
    # The original executable and every published file are checked here.
    artifacts = output/'artifacts'
    execution = s.read(artifacts/'execution.json')
    record = s.read(output/'producer.json')
    context = {k:record[k] for k in ['sourceCommit', 'runId']}
    rows = []
    run_probe(output, artifacts/'disconnected-probe')
    for run in execution['runs']:
        work = Path(run['work'])
        actual = [s.file_row(p, work/'published') for p in sorted((work/'published').iterdir()) if p.is_file()]
        s.require(actual == run['published'], 'Published executable/CLR/native bytes changed before replay')
        results = artifacts/('disconnected-'+run['profile']+'-'+run['tfm'])
        invoke([work/'published/Consumer', run['profile'], results],
               results.parent/(results.name+'-execute'), cwd=work, timeout=60)
        package, = [r for r in record['packages'] if r['profile'] == run['profile']]
        native = package_inventory(output/'feed'/package['path'], run['profile'], context)[1]
        validate_result(s.read(results/'result.json'), run['profile'], run['tfm'], run['runtime'], native)
        s.require(actual == [s.file_row(p, work/'published') for p in sorted((work/'published').iterdir()) if p.is_file()],
                  'Published bytes changed during replay')
        rows.append(dict(profile=run['profile'], tfm=run['tfm'], publishedBytesUnchanged=True,
                         result=s.file_row(results/'result.json', artifacts)))
    s.require(len(rows) == 4, 'Four original-program replays required')
    s.save(artifacts/'disconnected.json', dict(status='verified-disconnected-headless-replays',
           sourceCommit=context['sourceCommit'], runId=context['runId'], runs=rows, limits=LIMITS))
    print('HOSTED_HEADLESS_51_DISCONNECTED_OK original_programs=4 probe_cases=18', flush=True)


def require_consumer_environment():
    s.require(platform.system() == 'Linux' and platform.machine() == 'x86_64',
              'Native x64 Linux consumer required')
    s.require(not any(shutil.which(t) for t in ['gcc', 'g++', 'clang', 'clang++', 'cc', 'c++', 'cmake', 'ninja']),
              'Native compiler present in independent consumer')
    s.require(not any(p in os.environ for p in ['DISPLAY', 'WAYLAND_DISPLAY', 'LD_LIBRARY_PATH', 'LD_PRELOAD', 'LD_AUDIT'])
              and not any(k.startswith(('OPENCV_', 'OpenCvSharp')) for k in os.environ),
              'Display/native loader override present')
    s.require(not any(Path(p).exists() for p in ['/repository', '/workspace', '/repo-input', '/upstream-input', '/tmp/.X11-unix']),
              'Producer source/display path visible in consumer')


def render_consumer(repo):
    text = (repo/'tools/LinuxHeadlessPackageSmoke/Program.cs').read_text(encoding='utf-8-sig')
    text = replace_once(text, 'object image = CheckImage();', 'object image = CheckImage(output);')
    text = replace_once(text, 'private static object CheckImage()', 'private static object CheckImage(string output)')
    text = replace_once(text, 'byte[] png = Codec.ImEncode(".png", image);',
                        'byte[] png = Codec.ImEncode(".png", image);\n            File.WriteAllBytes(Path.Combine(output, "pixels.png"), png);')
    text = replace_once(text, 'Directory.GetFiles(AppContext.BaseDirectory, "*.so*")',
                        'Directory.GetFiles(AppContext.BaseDirectory, "*.so*")\n                .Where(path => Path.GetFileName(path).StartsWith("libopencv_", StringComparison.Ordinal) || Path.GetFileName(path) == "libJYPPX.OpenCV.Native.so")')
    return text.encode()


def run_probe(output, prefix):
    import resource
    def bounded():
        resource.setrlimit(resource.RLIMIT_AS, (512*1024**2, 512*1024**2))
        resource.setrlimit(resource.RLIMIT_CPU, (10, 10))
    result = subprocess.run([str(output/'probe')], capture_output=True, timeout=15, preexec_fn=bounded)
    Path(str(prefix)+'.stdout.log').write_bytes(result.stdout)
    Path(str(prefix)+'.stderr.log').write_bytes(result.stderr)
    s.require(result.returncode == 0 and not result.stderr and json.loads(result.stdout) == s.read(output/'probe.stdout.json'),
              'Actual-library Protobuf replay differs')
    s.fixed_probe(json.loads(result.stdout))


def validate_result(result, profile, tfm, runtime, native):
    s.require(result['status'] == 'passed' and result['profile'] == profile
              and result['openCvVersion'] == '5.1.0' and result['targetFramework'] == tfm
              and result['runtimeVersion'] == runtime, 'Executed headless profile/framework differs')
    expected = [dict(name=n, bytes=len(b), sha256=s.sha(b)) for n,b in sorted(native.items())]
    s.require(result['nativeFiles'] == expected and len(native) == (49 if profile == 'full' else 19)
              and not any(GUI.search(n) for n in native), 'Executed native payload differs')
    checks = result['highgui']['checks']
    s.require(result['highgui']['status'] == 'passed' and len(checks) == 6
              and {r['name'] for r in checks} == {'NamedWindow', 'DestroyWindow', 'ImShow', 'CreateTrackbar', 'GetCurrentUIFramework', 'WaitKey'}
              and all(r['nativeRecovery'] is True and r['status'] == ('NOT_LINKED' if profile == 'full' else 'entrypoint-absent')
                      for r in checks), 'GUI negative/recovery contract differs')
    s.require(result['image']['exactPixelRoundtrip'] is True and result['video']['frameCount'] == 3
              and result['video']['endOfFileVerified'] is True, 'PNG/MJPG execution differs')
    missing = result['missingVideo']
    s.require(missing['status'] == 'returned-false' and missing['attempts'] == 2
              and missing['tasksBefore'] == missing['tasksAfter'] and missing['socketsBefore'] == missing['socketsAfter']
              and missing['fileHandleLeaked'] is False, 'Missing-file VideoIO recovery differs')
    s.require(result['dnn']['status'] == ('passed' if profile == 'full' else 'omitted')
              and result['dnn']['inferenceExecuted'] is (profile == 'full'), 'Full/Mini DNN boundary differs')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('phase', choices=['host-produce', 'host-consume', 'produce', 'consume', 'replay'])
    p.add_argument('--repository', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--input', type=Path)
    p.add_argument('--distro', choices=sorted(IMAGES))
    a = p.parse_args(); repo = a.repository.resolve(); output = a.output.resolve()
    if a.phase.startswith('host-'):
        host(repo, output, a.phase[5:], a.input.resolve() if a.input else None, a.distro)
    elif a.phase == 'produce':
        produce(repo, output)
    elif a.phase == 'consume':
        consume(repo, output)
    else:
        replay(repo, output)


if __name__ == '__main__':
    main()
