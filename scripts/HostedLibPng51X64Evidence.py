"""Retain the current hosted Windows x64 default-patch builds and same-run consumers."""
import argparse
import copy
import hashlib
import io
import json
from pathlib import Path
import re
import struct
import subprocess
import xml.etree.ElementTree as ET
import zipfile
import zlib

PREFIX = 'packaging/release/opencv-5.1.0-hosted-libpng-x64'
RUN = 48233730659
COMMIT = '2b3942afbf7da13bb6526cd9146699acc734bf64'
WORKFLOW = '.github/workflows/windows-x64-51-preview.yml'
PRODUCER = 'scripts/HostedWindowsX6451.ps1'
OWN = ['scripts/HostedLibPng51X64Evidence.py', 'scripts/Test-HostedLibPng51X64Evidence.ps1',
       'scripts/New-LibPng51RuntimeCandidates.py', PREFIX+'-evidence.schema.json']
REFS = ['packaging/release/opencv-5.1.0-libpng-default-runtime-evidence.json',
        'packaging/release/opencv-5.1.0-libpng-review-evidence.json',
        'packaging/runtime/opencv-5.1.0-hosted-windows-x64-evidence.json',
        'packaging/release/opencv-5.1.0-hosted-libpng-first-attempt.json']
LIMITS = dict.fromkeys(['publicationAllowed', 'activeIdentityPromoted', 'allRidsRemediated', 'historicalPackagesRemediated',
    'actualHostedStaticLibraryControlMeasured', 'completeComponentReview', 'finalSbomApproved',
    'packageWideAotCompatibility', 'consumerWithoutInstalledSdk', 'arbitraryModelsValidated',
    'cameraNetworkValidated', 'managedExploitabilityDemonstrated', 'laterSourceCompleteSuiteClaimed'], False)
COVERAGE = dict(upstreamBuilds=2, independentMinimalUpstreamBuild=True, nativeCtest=6, managedFrameworks=15,
    managedConsumers=4, aotPublishes=2, aotConsumers=2, packageConsumerPngs=6, packageConsumerVideoFrames=18,
    hostedInvariantGuards=173, sourcePatchCount=3, defaultLibPngPatchBuilt=True, candidateSpdxInventories=3)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def row(path, raw):
    return dict(path=path, bytes=len(raw), sha256=sha(raw))


def canonical(raw):
    return (raw.decode('utf-8-sig').replace('\r\n', '\n').replace('\r', '\n').rstrip()+'\n').encode()


def encoded(value):
    return (json.dumps(value, indent=2)+'\n').encode()


def unpack(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        names = z.namelist()
        require(z.testzip() is None and len(names) == len(set(names)), 'ZIP CRC or duplicate names differ')
        require(all(not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)', n) for n in names), 'Unsafe archive path')
        return {n: z.read(n) for n in names if not n.endswith('/')}


def basename(path):
    return path.replace('\\', '/').rsplit('/', 1)[-1]


def context(repo):
    git = lambda name: subprocess.check_output(['git', '-C', str(repo), 'show', COMMIT+':'+name])
    implementation = git(PRODUCER).decode('utf-8-sig')
    source_list = re.search(r'\$sourcePaths = \[string\[\]\]@\((.*?)\)\s*\[Array\]', implementation, re.S)
    require(source_list is not None, 'Executed producer input declaration missing')
    names = sorted(re.findall(r"'([^']+)'", source_list.group(1)))
    require(len(names) == len(set(names)) and 'scripts/Apply-LibPng51StreamPatch.ps1' in names
        and 'packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch' in names, 'Executed producer lacks the libpng tool/patch closure')
    sources = {n: git(n) for n in names}
    sources['scripts/Test-ProjectInvariants.ps1'] = git('scripts/Test-ProjectInvariants.ps1')
    sources['packaging/release/local-release-candidate-closeout.json'] = git('packaging/release/local-release-candidate-closeout.json')
    for name in names:
        require(canonical((repo/name).read_bytes()) == canonical(sources[name]), 'Current producer input differs from executed source: '+name)
    return dict(sources=sources, sourceInputs=[row(n, sources[n]) for n in names],
        own=[row(n, canonical((repo/n).read_bytes())) for n in OWN], refs=[row(n, (repo/n).read_bytes()) for n in REFS])


def pe_machine(raw):
    require(len(raw) >= 128 and raw[:2] == b'MZ', 'Actual PE executable is missing')
    offset = struct.unpack_from('<I', raw, 60)[0]
    require(offset >= 64 and offset+24 <= len(raw) and raw[offset:offset+4] == b'PE\0\0', 'Malformed PE header')
    return struct.unpack_from('<H', raw, offset+4)[0]


def ctest_passed(text):
    rows = re.findall(r'^([1-3])/3 Test #\1: (JYPPX\.OpenCV\.\S+)\s+\.+\s+Passed\s+[0-9.]+ sec\s*$', text, re.M)
    return rows == [('1', 'JYPPX.OpenCV.NativeSmoke'), ('2', 'JYPPX.OpenCV.NativeAbiGeneratedCheck'), ('3', 'JYPPX.OpenCV.NativeAbiExportAudit')] and re.search(r'^100% tests passed(?:, 0 tests failed)? out of 3\r?$', text, re.M) is not None


def png_pixels(raw):
    require(raw[:8] == b'\x89PNG\r\n\x1a\n', 'Actual PNG signature missing')
    offset, payload, header, ended = 8, b'', None, False
    while offset < len(raw):
        require(offset+12 <= len(raw), 'Truncated ordinary PNG chunk')
        size = struct.unpack_from('>I', raw, offset)[0]
        kind = raw[offset+4:offset+8]; body = raw[offset+8:offset+8+size]
        require(offset+12+size <= len(raw) and zlib.crc32(kind+body) & 0xffffffff == struct.unpack_from('>I', raw, offset+8+size)[0], 'PNG chunk CRC differs')
        if kind == b'IHDR':
            header = struct.unpack('>IIBBBBB', body)
        elif kind == b'IDAT':
            payload += body
        elif kind == b'IEND':
            require(size == 0 and offset+12 == len(raw), 'PNG must end exactly')
            ended = True
        offset += size+12
    require(header == (2, 2, 8, 0, 0, 0, 0) and ended, 'Actual known PNG geometry/format differs')
    inflated = zlib.decompress(payload)
    require(len(inflated) == 6, 'Unexpected ordinary PNG scanline size')
    previous, pixels = [0, 0], []
    for start in [0, 3]:
        method = inflated[start]; require(method <= 4, 'Unsupported PNG filter')
        line = []
        for x in range(2):
            a = line[x-1] if x else 0; b = previous[x]; c = previous[x-1] if x else 0
            p = a+b-c
            paeth = min([(abs(p-a), 0, a), (abs(p-b), 1, b), (abs(p-c), 2, c)])[2]
            predictor = [0, a, b, (a+b)//2, paeth][method]
            line.append((inflated[start+1+x]+predictor) & 255)
        pixels.extend(line); previous = line
    require(pixels == [7, 7, 7, 7], 'Independently decoded PNG pixels differ')


def avi_frames(raw):
    require(raw[:4] == b'RIFF' and raw[8:12] == b'AVI ' and struct.unpack_from('<I', raw, 4)[0]+8 == len(raw), 'Actual ordinary AVI boundary differs')
    result = []
    def chunks(start, end):
        while start < end:
            require(start+8 <= end, 'Truncated AVI chunk')
            tag = raw[start:start+4]; size = struct.unpack_from('<I', raw, start+4)[0]; finish = start+8+size
            require(finish <= end, 'AVI chunk exceeds its parent')
            if tag == b'LIST':
                require(size >= 4, 'Truncated AVI list type'); chunks(start+12, finish)
            elif tag.endswith(b'dc'):
                result.append(raw[start+8:finish])
            start = finish+(size & 1)
        require(start == end, 'AVI padding boundary differs')
    chunks(12, len(raw)); require(len(result) == 3, 'Exactly three actual encoded video frames required')
    return result


def validate(record, files, ctx):
    require(record['schemaVersion'] == 1 and record['status'] == 'verified-hosted-win-x64-default-libpng-builds'
        and record['runId'] == RUN and record['executedSourceCommit'] == COMMIT and record['coverage'] == COVERAGE
        and record['limits'] == LIMITS and record['openReleaseGates'] == 9, 'Hosted scope/source/release boundary differs')
    require(record['files'] == [row(n, b) for n, b in sorted(files.items())], 'Raw retained inventory differs')
    require(record['generatorInputs'] == ctx['own'] and record['references'] == ctx['refs'], 'Current review tools or historical evidence differ')
    for entry in ctx['own']:
        require(row(entry['path'], files['review-tools/'+entry['path']]) == entry, 'Retained review tool differs from its current input binding')
    for name, raw in ctx['sources'].items():
        require(files['executed/'+name] == raw, 'Actual executed Git source snapshot differs')
    run = json.loads(files['run.json']); jobs = json.loads(files['jobs.json']); artifacts = json.loads(files['artifacts.json'])
    require(run['id'] == RUN and run['head_sha'] == COMMIT and run['status'] == 'completed' and run['conclusion'] == 'success'
        and run['path'] == WORKFLOW and run['event'] == 'workflow_dispatch' and run['head_branch'] == 'opencv5.x', 'Successful exact hosted dispatch required')
    require(jobs['total_count'] == len(jobs['jobs']) == 5 and {j['name'] for j in jobs['jobs']} == {'validate', 'produce (full)', 'produce (mini)', 'consume (full)', 'consume (mini)'}
        and all(j['run_id'] == RUN and j['head_sha'] == COMMIT and j['conclusion'] == 'success' for j in jobs['jobs']), 'All five same-run jobs must finish successfully')
    require(artifacts['total_count'] == len(artifacts['artifacts']) == len(record['artifacts']) == 4, 'Four original hosted artifact ZIPs required')
    for artifact in record['artifacts']:
        observed = next(a for a in artifacts['artifacts'] if a['id'] == artifact['id'])
        require(not observed['expired'] and observed['name'] == artifact['name'] and observed['digest'] == artifact['githubDigest'] == 'sha256:'+artifact['sha256'], 'GitHub original artifact digest differs')
    declarations = re.findall(r'^\s+Name = "([^"\r\n]+)"\s*$', ctx['sources']['scripts/Test-ProjectInvariants.ps1'].decode('utf-8-sig'), re.M)
    log = files['complete-job-logs.txt'].decode('utf-8-sig')
    require(len(declarations) == 173 and re.findall(r'==> ([^\r\n]+)', log) == declarations
        and re.findall(r'<== ([^\r\n]+) passed\r?$', log, re.M) == declarations
        and log.count('Project invariant guard suite passed. Guards run: 173.') == 1, 'Actual complete ordered 173-guard validation required')
    expected_candidate = json.loads(ctx['sources']['packaging/release/local-release-candidate-closeout.json'])['CandidateId']
    require(expected_candidate in log, 'Hosted validation did not check its exact source canonical record')
    media = json.loads(files['independent-media.json'])
    require(media['status'] == 'independently-decoded-valid-native-smoke-media' and media['runId'] == RUN
        and media['pngs'] == 6 and media['mjpgFrames'] == 18 and media['decoder'] == 'Pillow'
        and len(media['rows']) == 6 and media['auditor'] == row('audit-media.py', files['independent-media/audit-media.py']),
        'Independent native smoke-media audit differs')
    all_packages, managed = [], []
    for profile in ['full', 'mini']:
        producer_root = profile+'/producer/'; consumer_root = profile+'/consumer/'
        load = lambda name: json.loads(files[name])
        inputs, producer = load(producer_root+'inputs.json'), load(producer_root+'producer.json')
        consumer_inputs, execution = load(consumer_root+'inputs.json'), load(consumer_root+'execution.json')
        contract = json.loads(ctx['sources']['packaging/runtime/runtime-windows-x64-51-preview.json'])
        require(producer['status'] == execution['status'] == 'verified-hosted-preview-only'
            and producer['upstream'] == contract['upstream'] and producer['nativeArchitecture'] == 'X64'
            and execution['producerManifest'] == row('producer.json', files[producer_root+'producer.json']),
            'Native build/source identity and exact downloaded producer receipt differ')
        for value in [inputs, producer, consumer_inputs, execution]:
            require(value['sourceCommit'] == COMMIT and value['runId'] == str(RUN) and value['profile'] == profile and value['rid'] == 'win-x64'
                and value['publicationAllowed'] is False and value['activeIdentityPromoted'] is False, 'Same-run native producer/consumer identity differs')
        require(inputs['sourceInputs'] == consumer_inputs['sourceInputs'] == ctx['sourceInputs'], 'Actual producer/consumer source input bytes differ')
        for host in [inputs['host'], consumer_inputs['host']]:
            require(host['runnerArch'] == host['processArchitecture'] == host['osArchitecture'] == 'X64' and host['cpuArchitecture'] == 9
                and host['visualStudio'].startswith('18.') and host['compilerPeMachine'] == 0x8664
                and re.search(r'[\\/]Hostx64[\\/]x64[\\/]cl\.exe$', host['compiler'], re.I)
                and host['cmakeGeneratorToolset'] == 'host=x64', 'Authoritative native x64 toolchain required')
        require(producer['ctestPassed'] == 3 and producer['abiFunctions'] == (2669 if profile == 'full' else 527)
            and len(producer['modules']) == (17 if profile == 'full' else 6) and producer['contribUsed'] == (profile == 'full'), 'Native CTest/ABI/profile scope differs')
        build_log = files[producer_root+'opencv-build.stdout.log'].decode('utf-8-sig')
        patch_values = []
        for line in build_log.splitlines():
            if line.startswith('OpenCV source patch evidence: '):
                try: value = json.loads(line.removeprefix('OpenCV source patch evidence: '))
                except json.JSONDecodeError: continue
                if isinstance(value, list) and len(value) == 3 and value[-1].get('Cve') == 'CVE-2026-46675':
                    patch_values.append(value)
        require(len(patch_values) == 1 and patch_values[0][-1]['PatchedCanonicalSha256'] == '1a493c2e753105bf3a6532156427386cc90f1702db62d69b96b8d90b02a837fe'
            and patch_values[0][-1]['Sha256'] == 'd43e95a5478bdc07e4e4d02f4baea2d4a0655810caecf5e0bfe797084b23ac50'
            and build_log.index('CVE-2026-46675') < build_log.index('Building OpenCV 5.1.0')
            and 'pngrutil.c' in build_log, 'Actual default patch/source hash must be logged before fresh native compilation')
        ctest = files[producer_root+'wrapper-build.stdout.log'].decode('utf-8-sig')
        require(ctest_passed(ctest), 'All three ordered actual native CTest executions are required')
        require(execution['nativeManagedExecutions'] == 2 and execution['nativeAotPublishes'] == execution['nativeAotExecutions'] == 1, 'Both managed consumers and one AOT consumer per profile required')
        variant = next(v for v in record['variants'] if v['profile'] == profile)
        require(len(variant['packages']) == 2, 'Same-run managed/runtime pair required')
        for package in variant['packages']:
            recorded = next(p for p in producer['packages'] if p['path'] == package['fileName'])
            require({k: recorded[k] for k in ['bytes', 'sha256']} == {k: package[k] for k in ['bytes', 'sha256']}, 'Actual producer package differs')
            contents = package['entries']; spdx = load('spdx/'+package['fileName']+'.spdx.json')
            package_prefix = 'package-metadata/'+package['fileName']+'/'
            nuspec = next(e['path'] for e in contents if e['path'].endswith('.nuspec'))
            metadata = {n.tag.rsplit('}', 1)[-1]: n for n in ET.fromstring(files[package_prefix+nuspec]).iter()}
            require(metadata['version'].text == '5.1.0' and metadata['repository'].attrib.get('commit') == COMMIT,
                'Original candidate package version/repository commit differs')
            require(spdx['spdxVersion'] == 'SPDX-2.3' and spdx['packages'][0]['checksums'] == [dict(algorithm='SHA256', checksumValue=package['sha256'])]
                and spdx['packages'][0]['licenseConcluded'] == spdx['packages'][0]['licenseDeclared'] == 'NOASSERTION'
                and spdx['creationInfo']['created'] == run['updated_at'], 'Package-bound candidate SPDX inventory differs')
            require({f['fileName'][2:]: next(c['checksumValue'] for c in f['checksums'] if c['algorithm'] == 'SHA256') for f in spdx['files']}
                == {e['path']: e['sha256'] for e in contents}, 'SPDX/native package entry digest differs')
            require({f['fileName'][2:]: next(c['checksumValue'] for c in f['checksums'] if c['algorithm'] == 'SHA1') for f in spdx['files']}
                == {e['path']: e['sha1'] for e in contents}, 'SPDX SHA1 file inventory differs')
            verification = hashlib.sha1(''.join(sorted(e['sha1'] for e in contents)).encode()).hexdigest()
            require(spdx['packages'][0]['packageVerificationCode']['packageVerificationCodeValue'] == verification, 'SPDX verification code differs')
            if package['fileName'].startswith('JYPPX.OpenCV.CSharp.API.'):
                require(len({e['path'].split('/')[1] for e in contents if e['path'].startswith('lib/') and e['path'].endswith('.dll')}) == 15, 'Fresh managed package lost target frameworks')
                managed.append(package)
            else:
                native = [e for e in contents if e['path'].startswith('runtimes/')]
                require({basename(e['path']): (e['bytes'], e['sha256']) for e in native} == {e['path']: (e['bytes'], e['sha256']) for e in producer['nativeFiles']}, 'Packaged native closure differs from producer')
            all_packages.append(package)
        for mode in ['net8.0', 'net10.0', 'aot']:
            prefix = consumer_root+mode+'/'
            value = load(prefix+'consumer.json'); aot = mode == 'aot'
            require(value['mode'] == mode and value['sourceCommit'] == COMMIT and value['runId'] == str(RUN) and value['profile'] == profile
                and value['nativeFiles'] == producer['nativeFiles'] and value['exitCode'] == value['warningCount'] == 0
                and value['status'] == 'verified-hosted-preview-only' and value['publicationAllowed'] is False and value['activeIdentityPromoted'] is False
                and all(value[k] == aot for k in ['publishAot', 'publishTrimmed', 'publishSingleFile', 'selfContained']), 'Actual managed/AOT consumer receipt differs')
            stdout = files[prefix+'execute.stdout.log'].decode('utf-8-sig')
            require(row(mode+'/execute.stdout.log', files[prefix+'execute.stdout.log']) == value['stdout']
                and row(mode+'/execute.stderr.log', files[prefix+'execute.stderr.log']) == value['stderr'], 'Actual consumer stdout/stderr digest differs')
            values = dict(re.findall(r'^([A-Za-z][A-Za-z0-9]*)=([^\r\n]+)\r?$', stdout, re.M))
            require(stdout.rstrip().endswith('HOSTED_WINDOWS_X64_51_SMOKE_OK') and values['pngPixelsExact'] == values['videoEof'] == 'true'
                and values['videoFrames'] == '3' and values['dnnInferenceCount'] == ('2' if profile == 'full' else '0')
                and values['dynamicCodeSupported'] == values['dynamicCodeCompiled'] == values['externalClrLoaded'] == str(not aot).lower(), 'Actual native image/video/ONNX/AOT markers differ')
            if aot:
                require(values['runtimeVersion'] == '10.0.15', 'Actual compiled AOT runtime differs')
            loaded = re.findall(r'^nativeLoaded=([^\r\n]+)\r?$', stdout, re.M)
            require({basename(p) for p in loaded} == {n['path'] for n in producer['nativeFiles']}
                and len({p.replace('\\', '/').rsplit('/', 1)[0].lower() for p in loaded}) == 1
                and all('/publish/' in p.replace('\\', '/').lower() for p in loaded), 'Native loaded outside same-run consumer publish output')
            published = {e['path']: e for e in value['publishedFiles']}
            if aot:
                require({name for name in published if name.lower().endswith('.dll')} == {n['path'] for n in producer['nativeFiles']},
                    'NativeAOT output unexpectedly contains managed DLLs')
                assets = load(prefix+'project.assets.json')
                require(all(name+'/10.0.15' in assets['libraries'] for name in ['Microsoft.DotNet.ILCompiler',
                    'runtime.win-x64.Microsoft.DotNet.ILCompiler', 'Microsoft.NET.ILLink.Tasks']), 'Actual AOT compiler/linker dependency versions differ')
            for entry in producer['nativeFiles']:
                require(published[entry['path']] == entry, 'Actual published native payload changed')
            executable = files[prefix+'HostedWindowsX64Consumer.exe']
            require(pe_machine(executable) == 0x8664 and sha(executable) == published['HostedWindowsX64Consumer.exe']['sha256'], 'Retained executable differs from actual published x64 image')
            cache = {basename(p['path']).lower(): p['sha256'] for p in value['packageArchives']}
            require(all(cache[p['fileName'].lower()] == p['sha256'] for p in variant['packages']), 'Fresh cache restored different package archives')
            png = files[prefix+'two-pixels.png']; avi = files[prefix+'three-frames.avi']
            require(sha(png) == values['pngSha256'] and sha(avi) == values['videoSha256'] and avi[:4] == b'RIFF' and avi[8:12] == b'AVI ', 'Actual native media bytes differ')
            png_pixels(png)
            decoded = next(r for r in media['rows'] if r['profile'] == profile and r['mode'] == mode)
            require(decoded['png'] == row('two-pixels.png', png) and decoded['avi'] == row('three-frames.avi', avi)
                and len(decoded['frames']) == 3, 'Independent media does not bind actual consumer output')
            for index, jpeg in enumerate(avi_frames(avi)):
                frame = decoded['frames'][index]; pixels = files[frame['pixels']['path']]
                colors = [120+10*index, 60+10*index, 20+10*index]
                require(len(pixels) == 32*24*3 and frame['index'] == index and frame['jpegSha256'] == sha(jpeg)
                    and frame['pixels'] == row(frame['pixels']['path'], pixels)
                    and frame['maxAbsoluteError'] == max(abs(value-colors[i % 3]) for i, value in enumerate(pixels)) <= 5,
                    'Independent actual MJPG frame identity/pixel values differ')
            for name in ['restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log']:
                require(re.search(r'\bwarning\b|\bIL[23]\d{3}\b|\bNU\d{4}\b', files[prefix+name].decode('utf-8-sig'), re.I) is None, 'Unreviewed restore/publish diagnostics')
    require(len(managed) == 2 and managed[0]['sha256'] == managed[1]['sha256'] and len({p['sha256'] for p in all_packages}) == 3, 'Independent producers must emit one identical managed package and two native profiles')


def collect(repo, root):
    ctx = context(repo); files = {}
    for name in ['run.json', 'jobs.json', 'artifacts.json', 'complete-job-logs.txt']:
        files[name] = (root/name).read_bytes()
    files['independent-media.json'] = (root/'independent-media.json').read_bytes()
    files['independent-media/audit-media.py'] = (root/'audit-media.py').read_bytes()
    for path in (root/'independent-media').glob('*.rgb'):
        files['independent-media/'+path.name] = path.read_bytes()
    artifact_meta = json.loads(files['artifacts.json']); downloads = []
    for item in sorted(artifact_meta['artifacts'], key=lambda v: v['name']):
        raw = (root/(item['name']+'.zip')).read_bytes()
        require(item['digest'] == 'sha256:'+sha(raw), 'Original GitHub artifact ZIP changed')
        members = unpack(raw)
        for name, data in members.items():
            require((root/'artifacts'/item['name']/name).read_bytes() == data, 'Extracted hosted artifact differs from original GitHub ZIP')
        downloads.append(dict(id=item['id'], name=item['name'], bytes=len(raw), sha256=sha(raw), githubDigest=item['digest']))
    variants = []
    for profile in ['full', 'mini']:
        producer = root/'artifacts'/('windows-x64-51-producer-'+profile)
        consumer = root/'artifacts'/('windows-x64-51-consumer-'+profile)
        for path in producer.iterdir():
            if path.is_file():files[profile+'/producer/'+path.name] = path.read_bytes()
        for path in consumer.iterdir():
            if path.is_file():files[profile+'/consumer/'+path.name] = path.read_bytes()
        packages = []
        for path in sorted((producer/'packages').glob('*.nupkg')):
            raw = path.read_bytes(); contents = unpack(raw)
            packages.append(dict(fileName=path.name, bytes=len(raw), sha256=sha(raw), entries=[dict(**row(n, b), sha1=hashlib.sha1(b).hexdigest()) for n, b in sorted(contents.items())]))
            for name, data in contents.items():
                if not name.startswith(('lib/', 'runtimes/')):files['package-metadata/'+path.name+'/'+name] = data
            # The existing deterministic inventory generator supplies file-level
            # checksums only. It does not approve final component attribution.
            import importlib.util
            spec = importlib.util.spec_from_file_location('candidate_spdx', repo/'scripts/New-LibPng51RuntimeCandidates.py')
            module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
            inventory = module.spdx(path.name.removesuffix('.5.1.0.nupkg'), '5.1.0', contents, raw)
            inventory['creationInfo'] = dict(creators=['Tool: OpenCV-CSharp-API-hosted-libpng-x64-file-inventory'], created=json.loads(files['run.json'])['updated_at'])
            inventory['documentNamespace'] = 'https://github.com/guojin-yan/OpenCV-CSharp-API/spdx/hosted-libpng-x64/'+sha(raw)
            inventory['packages'][0]['sourceInfo'] = 'Unpublished hosted Windows x64 same-run package candidate; file inventory only. Full component attribution and final approval remain open.'
            files['spdx/'+path.name+'.spdx.json'] = encoded(inventory)
        variants.append(dict(profile=profile, packages=packages))
        producer_record = json.loads(files[profile+'/producer/producer.json'])
        runtime_path = next(p for p in (producer/'packages').glob('*.nupkg') if p.name.startswith('JYPPX.OpenCV.runtime.'))
        runtime_contents = unpack(runtime_path.read_bytes())
        for entry in producer_record['nativeFiles']:
            raw = runtime_contents['runtimes/win-x64/native/'+entry['path']]
            require(row(entry['path'], raw) == entry and pe_machine(raw) == 0x8664, 'Actual packaged native PE differs from producer')
        for mode in ['net8.0', 'net10.0', 'aot']:
            directory = consumer/mode; prefix = profile+'/consumer/'+mode+'/'
            for path in directory.iterdir():
                if path.is_file():files[prefix+path.name] = path.read_bytes()
            for name in ['two-pixels.png', 'three-frames.avi']:
                files[prefix+name] = (directory/'results'/name).read_bytes()
            files[prefix+'HostedWindowsX64Consumer.exe'] = (directory/'publish/HostedWindowsX64Consumer.exe').read_bytes()
            consumer_record = json.loads((directory/'consumer.json').read_bytes())
            published = {entry['path']: entry for entry in consumer_record['publishedFiles']}
            for entry in producer_record['nativeFiles']:
                raw = (directory/'publish'/entry['path']).read_bytes()
                require(row(entry['path'], raw) == entry and pe_machine(raw) == 0x8664, 'Actual published native PE differs from package')
            if mode != 'aot':
                assembly = (directory/'publish/JYPPX.OpenCV.CSharp.API.dll').read_bytes()
                require(sha(assembly) == published['JYPPX.OpenCV.CSharp.API.dll']['sha256'], 'Actual published managed assembly differs from consumer inventory')
                managed_path = next(p for p in (producer/'packages').glob('JYPPX.OpenCV.CSharp.API.*.nupkg'))
                with zipfile.ZipFile(managed_path) as managed_zip:
                    require(assembly == managed_zip.read('lib/'+mode+'/JYPPX.OpenCV.CSharp.API.dll'), 'Actual published managed assembly differs from same-run package')
    for name, raw in ctx['sources'].items():files['executed/'+name] = raw
    for name in OWN:files['review-tools/'+name] = canonical((repo/name).read_bytes())
    record = {'$schema': Path(PREFIX).name+'-evidence.schema.json', 'schemaVersion': 1,
        'status': 'verified-hosted-win-x64-default-libpng-builds', 'runId': RUN, 'executedSourceCommit': COMMIT,
        'artifactDirectory': 'artifacts/hosted-libpng51-x64', 'coverage': COVERAGE, 'limits': LIMITS, 'openReleaseGates': 9,
        'generatorInputs': ctx['own'], 'references': ctx['refs'], 'artifacts': downloads, 'variants': variants,
        'files': [row(n, b) for n, b in sorted(files.items())]}
    validate(record, files, ctx)
    path = repo/PREFIX/'evidence.zip'; require(not path.exists(), 'Preserve previous collections')
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, raw in sorted(files.items()):
            item = zipfile.ZipInfo(name, (2000, 1, 1, 0, 0, 0)); item.compress_type = zipfile.ZIP_DEFLATED; z.writestr(item, raw)
    record['archive'] = row(PREFIX+'/evidence.zip', path.read_bytes())
    (repo/(PREFIX+'-evidence.json')).write_bytes(encoded(record))
    print('HOSTED_LIBPNG_51_X64_COLLECTED upstream_builds=2 ctest=6 managed=4 aot=2 ordered_guards=173', flush=True)


def verify(repo, require_artifacts):
    record = json.loads((repo/(PREFIX+'-evidence.json')).read_bytes()); raw = (repo/PREFIX/'evidence.zip').read_bytes()
    require(record['archive'] == row(PREFIX+'/evidence.zip', raw), 'Durable hosted evidence ZIP changed')
    files = unpack(raw); ctx = context(repo); validate(record, files, ctx)
    if require_artifacts:
        root = repo/record['artifactDirectory']
        for item in record['artifacts']:
            raw = (root/(item['name']+'.zip')).read_bytes()
            require(sha(raw) == item['sha256'] and len(raw) == item['bytes'], 'Original external artifact ZIP differs')
            contents = unpack(raw)
            if '-producer-' in item['name']:
                profile = item['name'].rsplit('-', 1)[-1]
                variant = next(v for v in record['variants'] if v['profile'] == profile)
                for package in variant['packages']:
                    raw_package = contents['packages/'+package['fileName']]
                    require(sha(raw_package) == package['sha256'] and len(raw_package) == package['bytes'], 'Original package payload differs from hosted artifact')
                    require([dict(**row(n, b), sha1=hashlib.sha1(b).hexdigest()) for n, b in sorted(unpack(raw_package).items())] == package['entries'],
                        'Actual original package entries differ from retained inventory')
    negatives = 0
    def reject(change_record=None, change_files=None):
        nonlocal negatives
        r, f = copy.deepcopy(record), dict(files)
        if change_record:change_record(r)
        if change_files:
            change_files(f); r['files'] = [row(n, b) for n, b in sorted(f.items())]
        try:validate(r, f, ctx)
        except (ValueError, KeyError, StopIteration, IndexError, struct.error, zlib.error, ET.ParseError):
            negatives += 1; return
        raise ValueError('Hosted semantic tampering fixture accepted')
    for key in LIMITS:reject(lambda r, key=key: r['limits'].__setitem__(key, True))
    for key in COVERAGE:reject(lambda r, key=key: r['coverage'].__setitem__(key, False))
    reject(lambda r:r.__setitem__('executedSourceCommit', '0'*40))
    reject(lambda r:r['variants'][0]['packages'][0].__setitem__('sha256', '0'*64))
    reject(change_files=lambda f:f.__setitem__('full/consumer/aot/HostedWindowsX64Consumer.exe', b'forged'))
    reject(change_files=lambda f:f.__setitem__('mini/consumer/net8.0/two-pixels.png', b'forged'))
    reject(change_files=lambda f:f.__setitem__('complete-job-logs.txt', b'incomplete suite'))
    reject(change_files=lambda f:f.__setitem__('independent-media/full-aot-0.rgb', bytes(32*24*3)))
    print('HOSTED_LIBPNG_51_X64_EVIDENCE_OK run='+str(RUN)+' builds=2 ctest=6 managed=4 aot=2 complete_guards=173 negative_fixtures='+str(negatives)+' publication=false', flush=True)


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__); p.add_argument('--repository-root', type=Path, required=True)
    p.add_argument('--collect-root', type=Path); p.add_argument('--require-artifacts', action='store_true'); a = p.parse_args()
    if a.collect_root:collect(a.repository_root.resolve(), a.collect_root.resolve())
    else:verify(a.repository_root.resolve(), a.require_artifacts)
