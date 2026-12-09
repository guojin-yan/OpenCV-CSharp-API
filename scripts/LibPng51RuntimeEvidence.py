"""Collect and verify the default-flow libpng fix, fresh runtimes and local package consumers."""
import argparse
import copy
import hashlib
import io
import json
from pathlib import Path
import re
import zipfile

from LibPng51DefaultHistory import PATHS, REVISION, projected

PREFIX = 'packaging/release/opencv-5.1.0-libpng-default-runtime'
AFTER = '1a493c2e753105bf3a6532156427386cc90f1702db62d69b96b8d90b02a837fe'
REFS = ['packaging/release/opencv-5.1.0-libpng-review-evidence.json',
        'packaging/release/opencv-5.1.0-windows-thirdparty-evidence.json',
        'packaging/release/opencv-5.1.0-linux-thirdparty-evidence.json',
        'packaging/release/opencv-5.1.0-final173-source-validation-evidence.json']
OWN = sorted(set(PATHS + ['scripts/Build-LibPng51Runtime.ps1', 'scripts/Measure-LibPng51RuntimeProbe.py',
    'scripts/Measure-LibPng51BuildBinding.py', 'scripts/New-LibPng51RuntimeCandidates.py',
    'scripts/Invoke-LibPng51LinuxConsumer.ps1', 'scripts/LibPng51RuntimeEvidence.py',
    'scripts/Test-LibPng51RuntimeEvidence.ps1', 'scripts/Test-LibPng51DefaultFlowHistory.ps1',
    'scripts/LibPng51DefaultHistory.py', 'scripts/LibPng51DefaultHistory.Common.ps1',
    'scripts/HistoricalBuild51.Common.ps1', 'scripts/Test-ProjectInvariant173Evidence.py',
    'scripts/Apply-LibPng51StreamPatch.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1',
    'scripts/Build-OpenCV.ps1', 'scripts/Audit-Linux51Runtime.py',
    'scripts/Invoke-Windows51ThirdPartyConsumer.ps1', 'scripts/Initialize-LocalLinux51ModuleConsumer.sh',
    'scripts/fixtures/libpng51-stream/stream_state.c', 'tools/LinuxPackageModuleSmoke/Program.cs',
    'tools/LinuxHeadlessPackageSmoke/consumer.csproj.in', 'tools/HostedWindowsX64PackageSmoke/Program.cs',
    'tools/Windows51ThirdPartyPackageSmoke/consumer.csproj.in',
    'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64',
    'packaging/release/opencv-5.1.0-libpng-default-flow-evolution.json',
    'packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch',
    'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch', PREFIX+'-evidence.schema.json']))
LIMITS = dict.fromkeys(['publicationAllowed', 'hostedValidated', 'activeSupportPromoted', 'allRidsRemediated',
    'historicalPackagesRemediated', 'completeComponentReview', 'finalSbomApproved',
    'managedExploitabilityDemonstrated', 'invalidInputUsed', 'unsafeReadSequenceUsed',
    'windowsProducerIsolationClaimed', 'separateMiniUpstreamBuild', 'laterSourceComplete173Claimed'], False)
COVERAGE = dict(platforms=2, upstreamBuilds=2, runtimePackages=4, nativeCtest=12,
    actualLibraryPngDecodes=6, actualLibraryDetachedStates=6, packageConsumerRuns=8,
    defaultFlowNegativeFixturesPerPlatform=14, historyNegativeFixturesPerPlatform=31,
    defaultFlowIntegrated=True, currentCandidatesRemediated=True)


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def row(name, raw):
    return dict(path=name, bytes=len(raw), sha256=sha(raw))


def canonical(raw):
    return (raw.decode('utf-8-sig').replace('\r\n', '\n').replace('\r', '\n').rstrip()+'\n').encode()


def unpack(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        names = z.namelist()
        require(z.testzip() is None and len(names) == len(set(names)), 'Archive CRC or duplicate entry differs')
        require(all(not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)', n) for n in names), 'Unsafe archive entry')
        return {n: z.read(n) for n in names if not n.endswith('/')}


def encoded(value):
    return (json.dumps(value, indent=2)+'\n').encode()


def archive_bytes(files):
    out = io.BytesIO()
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, raw in sorted(files.items()):
            item = zipfile.ZipInfo(name, (2000, 1, 1, 0, 0, 0))
            item.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(item, raw)
    return out.getvalue()


def leaf(path):
    return path.replace('\\', '/').rsplit('/', 1)[-1]


def validate(record, files, repo):
    require(record['schemaVersion'] == 1 and record['status'] == 'verified-default-flow-and-local-x64-runtime-candidates'
        and record['buildBaseCommit'] == REVISION and record['worktreeChangesIncluded'] is True
        and record['limits'] == LIMITS and record['coverage'] == COVERAGE and record['openReleaseGates'] == 9,
        'Default runtime scope or release boundary differs')
    require(record['files'] == [row(n, b) for n, b in sorted(files.items())], 'Retained file inventory differs')
    if (repo/'packaging/codec/jp2-icc-5.1.0-evolution.json').is_file():
        from ManagedPreflight51History import previous,transition
        history=transition(repo)
        measured=lambda n:previous(repo,n,(repo/n).read_bytes(),history)
    else:measured=lambda n:(repo/n).read_bytes()
    require(record['generatorInputs'] == [row(n, canonical(measured(n))) for n in OWN], 'Reviewed current tools differ')
    for name in OWN:
        require(files['tools/'+name] == canonical(measured(name)), 'Retained tool is not the reviewed current source')
    require(record['references'] == [row(n, (repo/n).read_bytes()) for n in REFS], 'Historical evidence was rewritten')
    for name in PATHS:
        require(projected(repo, name, (repo/name).read_bytes()) != (repo/name).read_bytes(), 'Exact historical predecessor projection required')
    review = json.loads((repo/REFS[0]).read_bytes())
    require(review['limits']['productionDefaultIntegrated'] is False and review['limits']['runtimePackagesRebuilt'] is False,
            'Original isolated review must retain its historical scope')
    managed = record['managed']
    require(managed['sha256'] == 'b72f73c76c433a1655163cbb37271bc2203be06871025e3649bd260e15b76123'
        and managed['bytes'] == 11926474, 'Reuse the exact delivered managed package')
    for platform, rid in [('windows', 'win-x64'), ('linux', 'ubuntu.22.04-x64')]:
        prefix = platform+'/'
        load = lambda name: json.loads(files[prefix+name])
        build = load('build/build.json')
        require(build['status'] == 'verified-local-libpng-runtime-build' and build['rid'] == rid
            and build['baseCommit'].strip() == REVISION and build['worktreeChangesIncluded'] is True
            and build['upstreamCommit'] == 'e4f78fbcf1a773fbed69e14500e8b734963eb585'
            and build['contribCommit'] == 'b67a855188a3d683813731010f6d39ac614733a4'
            and all(v is False for v in build['limits'].values()), 'Actual official-source local build identity differs')
        require(set(build['modifiedOpenCvFiles']) == {'3rdparty/libpng/pngrutil.c', 'modules/photo/src/ccm/ccm.cpp',
            '3rdparty/protobuf/src/google/protobuf/extension_set_inl.h', '3rdparty/protobuf/src/google/protobuf/wire_format.cc',
            '3rdparty/protobuf/src/google/protobuf/wire_format_lite.h'}, 'Unexpected upstream source modifications')
        executed = unpack(files[prefix+'build/executed-inputs.zip'])
        require(sorted(build['executedInputs'], key=lambda e: e['path']) == [row(n, executed[n]) for n in sorted(executed)], 'Actual executed build input inventory differs')
        for name, raw in executed.items():
            require(canonical(raw) == canonical((repo/name).read_bytes()), 'Current build input differs from actual executed snapshot: '+name)
        require(len(build['profiles']) == 2 and {p['profile'] for p in build['profiles']} == {'full', 'mini'}, 'Both native profiles required')
        for step in build['steps']:
            require(step['exitCode'] == 0 and step['elapsedSeconds'] >= 0, 'Unsuccessful actual build step')
            for stream in ['stdout', 'stderr']:
                entry = step[stream]
                require(row(entry['path'], files[prefix+'build/'+leaf(entry['path'])]) == entry, 'Actual build log differs')
        for profile in build['profiles']:
            name = profile['profile']
            require(profile['ctestPassed'] == 3 and profile['separateMinimalUpstreamBuild'] is False
                and b'100% tests passed, 0 tests failed out of 3' in files[prefix+'build/'+name+'-ctest.stdout.log'], 'Actual three native CTests per profile required')
        probe = load('build/libpng-probe/run.json')
        binding = load('build/build-binding/binding.json')
        binding_root = prefix+'build/build-binding/'
        require(binding['buildReceiptSha256'] == sha(files[prefix+'build/build.json']) and binding['exactArchiveMember'] is True
            and binding['sourceCanonicalSha256'] == AFTER and binding['rid'] == rid, 'Actual compiled source binding differs')
        require(binding['captureTool'] == row('scripts/Measure-LibPng51BuildBinding.py', (repo/'scripts/Measure-LibPng51BuildBinding.py').read_bytes()),
            'Actual post-build capture tool differs')
        for entry in binding['files']:
            require(row(entry['path'], files[binding_root+entry['path']]) == {k: entry[k] for k in ['path', 'bytes', 'sha256']}, 'Retained actual compile/link inputs differ')
        require(sha(canonical(files[binding_root+'source/pngrutil.c'])) == AFTER
            and sha(files[binding_root+'pngrutil.object']) == binding['compiledObjectSha256']
            and sum(m['sha256'] == binding['compiledObjectSha256'] for m in binding['archiveMembers']) == 1,
            'Exact patched source and archived compiled object required')
        raw_archive = files[binding_root+'libpng.a']
        offset, members = 8, []
        require(raw_archive[:8] == b'!<arch>\n', 'Actual libpng static library missing')
        while offset < len(raw_archive):
            header = raw_archive[offset:offset+60]
            require(len(header) == 60 and header[-2:] == b'`\n', 'Malformed static archive')
            size = int(header[48:58]); payload = raw_archive[offset+60:offset+60+size]
            require(len(payload) == size, 'Truncated static archive')
            members.append(dict(name=header[:16].decode().strip(), bytes=size, sha256=sha(payload)))
            offset += 60+size+size % 2
        require(members == binding['archiveMembers'] and offset == len(raw_archive), 'Actual static archive members differ')
        require(probe['library']['sha256'] == sha(raw_archive) and probe['zlibLibrary']['sha256'] == sha(files[binding_root+'zlib.a'])
            and probe['compileExitCode'] == probe['runExitCode'] == 0 and probe['invalidInputUsed'] is False
            and probe['unsafeReadSequenceUsed'] is False, 'Actual rebuilt library probe binding differs')
        value = json.loads(files[prefix+'build/libpng-probe/probe.stdout.json'])
        require(value == probe['probe'] and value['libpngVersion'] == '1.6.57' and value['lifecycleContractFailures'] == 0
            and len(value['rows']) == 3 and all(x['detached'] and x['pixelsVerified'] for x in value['rows']), 'All ordinary PNG pixel/state controls must pass')
        for entry in probe['files']:
            require(row(entry['path'], files[prefix+'build/libpng-probe/'+leaf(entry['path'])]) == entry, 'Actual PNG fixture or probe log differs')
        flow = load('flow.json')
        require(flow['status'] == 'passed' and flow['platform'] == platform and flow['libpngIntegrated'] is True
            and flow['patchCount'] == 3 and flow['rejectedInputs'] == 14 and flow['lineEndings'] == 2
            and all(flow[k] is True for k in ['idempotence', 'legacy50Compatible', 'rejectedInputsPreserveSourceAndOutput',
                'describeOnlyPreservesSource', 'realBuildEntrypoint', 'realCMakeOrderingFixture'])
            and flow['freshOpenCvBuild'] is False, 'Current default-flow fixture scope differs')
        for entry in flow['sourceInputs']:
            require(entry == row(entry['path'], canonical((repo/entry['path']).read_bytes())), 'Actual tested flow input differs')
        require(b'negatives=14 real_cmake_ordering=true' in files[prefix+'flow.log']
            and b'exact_scripts=11 negative_fixtures=31' in files[prefix+'history.log'], 'Actual flow/history completion logs required')
        manifest = load('packages.json')
        require(manifest['publicationAllowed'] is False and manifest['managed'] == managed
            and len(manifest['packages']) == 2 and manifest['build']['sha256'] == sha(files[prefix+'build/build.json']), 'Candidate manifest differs')
        consumers = load('consumers/execution.json')
        require(len(consumers['runs']) == 4 and consumers['publicationAllowed'] is False and consumers['loaderOverridesAbsent'] is True,
            'Four actual package consumers per platform required')
        if platform == 'windows':
            require(consumers['sdkInstalled'] is True and consumers['producerIsolationClaimed'] is False, 'Windows isolation must not be inferred')
        else:
            require(consumers['consumerRid'] == rid and consumers['compilerAbsent'] is True and consumers['producerPathsAbsent'] is True,
                'Linux consumer must be separate from native producer')
            inspection = json.loads(files['validation/linux-consumer-inspect.json'])[0]
            mounts = inspection['Mounts']
            require({m['Destination'] for m in mounts} == {'/consumer', '/kit', '/kit/toolchain'}
                and all(not m['RW'] for m in mounts if m['Destination'].startswith('/kit'))
                and next(m for m in mounts if m['Destination'] == '/consumer')['Type'] == 'volume',
                'Actual Linux container must have only the read-only consumer kit/toolchain and its fresh consumer volume')
            require(b'LOCAL_LINUX_51_MODULE_CONSUMER_READY distro=ubuntu version=22.04' in files['validation/linux-consumer-init.log'],
                'Actual checksum-verified consumer initialization required')
        require({(r['profile'], r['targetFramework']) for r in consumers['runs']} == {(p, t) for p in ['full', 'mini'] for t in ['net8.0', 'net10.0']}, 'Consumer framework/profile matrix differs')
        for candidate in manifest['packages']:
            name, version = candidate['packageId'], candidate['packageVersion']
            require(version == '5.1.0-libpng.8488544' and candidate['rid'] == rid, 'Candidate identity differs')
            native = [e for e in candidate['entries'] if e['path'].startswith('runtimes/')]
            profile = next(p for p in build['profiles'] if p['profile'] == candidate['profile'])
            require({leaf(e['path']): (e['bytes'], e['sha256']) for e in native}
                == {leaf(e['path']): (e['bytes'], e['sha256']) for e in profile['files']}, 'Candidate native payload differs from freshly built runtime')
            package_prefix = prefix+'package-metadata/'+name+'/'
            metadata = json.loads(files[package_prefix+'build/libpng-remediation.json'])
            parent_record = json.loads((repo/(REFS[1] if platform == 'windows' else REFS[2])).read_bytes())
            parent = next(p for p in parent_record['packages'] if p['profile'] == candidate['profile']
                and (platform == 'windows' or p['flavor'] == 'preview'))
            parent_path = parent.get('path', parent.get('artifactPath'))
            require(metadata['parentNoticePackage'] == {k: v for k, v in dict(path=parent_path, bytes=parent['bytes'], sha256=parent['sha256']).items()},
                'Candidate must bind the exact retained parent notice package')
            for entry in parent['entries']:
                if entry['path'].startswith('licenses/') or entry['path'] == 'THIRD_PARTY_NOTICES.txt':
                    require(row(entry['path'], files[package_prefix+entry['path']]) == {k: entry[k] for k in ['path', 'bytes', 'sha256']},
                        'Original component notice/license bytes changed')
            require(metadata == candidate['remediation'] and metadata['candidateOnly'] is True
                and metadata['buildReceiptSha256'] == sha(files[prefix+'build/build.json'])
                and metadata['actualLibPngProbeSha256'] == sha(files[prefix+'build/libpng-probe/run.json'])
                and metadata['nativeFiles'] == native and all(v is False for v in metadata['limits'].values()), 'Front package remediation provenance differs')
            artifact = json.loads(files[package_prefix+'build/runtime-input.provenance.json'])
            require(len(artifact['OpenCvSourcePatches']) == len(artifact['OpenCvSourcePatchTools']) == 3
                and artifact['OpenCvSourcePatches'][2]['Cve'] == 'CVE-2026-46675'
                and artifact['OpenCvSourcePatches'][2]['CheckOnly'] is True, 'Artifact must check the libpng fix before staging')
            front = json.loads(files[package_prefix+'build/JYPPX.OpenCV.runtime.provenance.json'])
            front_rows = front['RuntimeFiles']+front['NativeLoaderFiles']
            require({e['ArtifactPath']: (e['Bytes'], e['Sha256']) for e in front_rows}
                == {e['path']: (e['bytes'], e['sha256']) for e in native}, 'Front provenance includes old native hashes')
            require(len(unpack(files[package_prefix+'build/pre-libpng-metadata.zip'])) > 0, 'Historical package metadata must be preserved separately')
            spdx = json.loads(files[prefix+'spdx/'+leaf(candidate['path'])+'.spdx.json'])
            require(spdx['spdxVersion'] == 'SPDX-2.3' and spdx['packages'][0]['checksums'] == [dict(algorithm='SHA256', checksumValue=candidate['sha256'])]
                and spdx['packages'][0]['licenseConcluded'] == 'NOASSERTION', 'Candidate inventory must not claim final component approval')
            require({f['fileName'][2:]: next(c['checksumValue'] for c in f['checksums'] if c['algorithm'] == 'SHA256') for f in spdx['files']}
                == {e['path']: e['sha256'] for e in candidate['entries']}, 'SPDX file inventory differs from package')
            verification = hashlib.sha1(''.join(sorted(next(c['checksumValue'] for c in f['checksums'] if c['algorithm'] == 'SHA1') for f in spdx['files'])).encode()).hexdigest()
            require(spdx['packages'][0]['packageVerificationCode']['packageVerificationCodeValue'] == verification, 'SPDX verification code differs')
        for run in consumers['runs']:
            candidate = next(p for p in manifest['packages'] if p['profile'] == run['profile'])
            require(run['status'] == 'passed' and run['exitCode'] == run['warnings'] == 0
                and run['packageSha256'] == candidate['sha256'] and run['packageVersion'] == candidate['packageVersion'], 'Actual successful candidate consumption required')
            run_name = run['profile']+'-'+run['targetFramework'] if platform == 'windows' else run['targetFramework']+'-'+run['profile']
            run_root = prefix+'consumers/'+run_name+'/'
            require(json.loads(files[run_root+'consumer.json']) == run, 'Actual consumer run receipt differs')
            require(sorted(e['sha256'] for e in run['cacheArchives']) == sorted([candidate['sha256'], managed['sha256']]), 'Fresh NuGet cache must contain the exact two candidate/managed archives')
            expected_restored = [e for e in candidate['entries'] if e['path'].startswith('runtimes/') or e['path'] in candidate['addedEntries']]
            require(sorted(run['restoredEntries'], key=lambda x: x['path']) == sorted(expected_restored, key=lambda x: x['path']), 'Restored native, notice or provenance bytes differ')
            published = {leaf(e['path']): e for e in run['publishedFiles']}
            native = [e for e in candidate['entries'] if e['path'].startswith('runtimes/')]
            require(all(leaf(e['path']) in published and all(published[leaf(e['path'])][k] == e[k] for k in ['bytes', 'sha256']) for e in native), 'Published native files differ')
            assembly = next(e for e in record['managedAssemblies'] if e['path'].startswith('lib/'+run['targetFramework']+'/'))
            require(published[leaf(assembly['path'])]['sha256'] == assembly['sha256'], 'Actual published managed assembly differs')
            stdout = files[run_root+'execute.stdout.log'].decode('utf-8-sig')
            diagnostic = files[run_root+'execute.stderr.log'].decode('utf-8-sig')
            expected_notice = r'\[ WARN:0@[0-9.]+\] global net_impl_backend\.cpp:388 setPreferableTarget Targets are not supported by the new graph engine for now\r?\n'
            require(re.fullmatch(expected_notice, diagnostic) is not None if run['profile'] == 'full' else diagnostic == '',
                'Unexpected native runtime diagnostic; only the reviewed Full graph-engine target notice is allowed')
            if platform == 'windows':
                require(all(s in stdout for s in ['pngPixelsExact=true', 'videoFrames=3', 'videoEof=true', 'HOSTED_WINDOWS_X64_51_SMOKE_OK']), 'Actual PNG/video smoke markers missing')
                require(('dnnInferenceCount=2' if run['profile'] == 'full' else 'dnn=entrypoint-absent') in stdout, 'Full ONNX/Mini omission result differs')
                paths = re.findall(r'^nativeLoaded=(.+)\r?$', stdout, re.M)
                require({leaf(p.strip()) for p in paths} == {leaf(e['path']) for e in native}
                    and all(p.strip().replace('\\', '/').lower().startswith((run['workingDirectory'].replace('\\', '/')+'/publish/').lower()) for p in paths), 'Native loaded outside the fresh application directory')
                for entry in run['retainedFiles']:
                    require(row(entry['path'], files[prefix+'consumers/'+entry['path']]) == entry, 'Actual consumer artifact bytes differ')
            else:
                result = json.loads(files[run_root+'result.json'])
                require(json.loads(stdout) == result and result['status'] == 'passed' and result['profile'] == run['profile']
                    and result['image']['exactPixelRoundtrip'] is True and result['video']['frameCount'] == 3
                    and result['video']['endOfFileVerified'] is True and result['managedAssemblySha256'] == assembly['sha256'], 'Actual Linux pixels/video/managed output differs')
                require(result['dnn']['status'] == ('passed' if run['profile'] == 'full' else 'omitted'), 'Actual Linux ONNX/profile boundary differs')
                expected_dir = '/consumer/runs/'+run_name+'/publish/'
                require(result['loadedOpenCvPaths'] and all(p.startswith(expected_dir) for p in result['loadedOpenCvPaths']), 'Linux loaded a producer or system native library')
    require(b'DEFAULT_51_ORIGINAL_FLOW_REPLAY_OK' in files['validation/original-flow-replay.log'], 'Original default-flow review replay is missing')


def collect(repo, root):
    files = {}
    for platform in ['windows', 'linux']:
        build = root/platform/'runtime-build'
        for path in build.rglob('*'):
            if path.is_file() and not any(p.endswith('-runtime') or 'attempt' in p for p in path.relative_to(build).parts):
                files[platform+'/build/'+path.relative_to(build).as_posix()] = path.read_bytes()
        package_root = root/platform/'packages'
        manifest = json.loads((package_root/'packages.json').read_bytes())
        files[platform+'/packages.json'] = (package_root/'packages.json').read_bytes()
        for package in manifest['packages']:
            raw = (package_root/leaf(package['path'])).read_bytes()
            require(package['sha256'] == sha(raw) and package['bytes'] == len(raw), 'Actual candidate archive changed')
            contents = unpack(raw)
            require(package['entries'] == [row(n, b) for n, b in sorted(contents.items())], 'Actual candidate entry bytes differ')
            for name, data in contents.items():
                if not name.startswith('runtimes/'):
                    files[platform+'/package-metadata/'+package['packageId']+'/'+name] = data
            files[platform+'/spdx/'+leaf(package['path'])+'.spdx.json'] = (package_root/(leaf(package['path'])+'.spdx.json')).read_bytes()
        for suffix in ['flow-current.json', 'flow-current.log', 'history-final.log']:
            target = {'flow-current.json': 'flow.json', 'flow-current.log': 'flow.log', 'history-final.log': 'history.log'}[suffix]
            files[platform+'/'+target] = (root/(platform+'-'+suffix)).read_bytes()
        consumer = root/(platform+'-consumers')
        if platform == 'linux':
            consumer = consumer/'artifacts'
        execution = json.loads((consumer/'execution.json').read_bytes())
        files[platform+'/consumers/execution.json'] = (consumer/'execution.json').read_bytes()
        if platform == 'windows':
            for run in execution['runs']:
                for entry in run['retainedFiles']:
                    files[platform+'/consumers/'+entry['path']] = (consumer/entry['path']).read_bytes()
                folder = run['profile']+'-'+run['targetFramework']
                files[platform+'/consumers/'+folder+'/consumer.json'] = (consumer/folder/'consumer.json').read_bytes()
        else:
            for path in consumer.rglob('*'):
                if path.is_file():
                    files[platform+'/consumers/'+path.relative_to(consumer).as_posix()] = path.read_bytes()
    for name in ['original-flow-replay-final.log', 'linux-consumer-init.log', 'linux-consumer-inspect.json',
                 'windows-build.log', 'linux-build.log', 'windows-consumers.log', 'linux-consumers.log']:
        files['validation/'+name.replace('original-flow-replay-final', 'original-flow-replay')] = (root/name).read_bytes()
    for name in ['collect-attempt1.log', 'continuations.json']:
        files['validation/'+name] = (root/name).read_bytes()
    for name in OWN:
        files['tools/'+name] = canonical((repo/name).read_bytes())
    managed = json.loads(files['windows/packages.json'])['managed']
    managed_raw = (repo/managed['path']).read_bytes()
    require(row(managed['path'], managed_raw) == managed, 'Actual delivered managed archive differs')
    assemblies = [row(n, b) for n, b in sorted(unpack(managed_raw).items()) if n.startswith('lib/') and n.endswith('.dll')]
    record = {'$schema': Path(PREFIX).name+'-evidence.schema.json', 'schemaVersion': 1,
        'status': 'verified-default-flow-and-local-x64-runtime-candidates', 'buildBaseCommit': REVISION,
        'worktreeChangesIncluded': True, 'coverage': COVERAGE, 'limits': LIMITS, 'openReleaseGates': 9,
        'managed': managed, 'managedAssemblies': assemblies,
        'generatorInputs': [row(n, canonical((repo/n).read_bytes())) for n in OWN],
        'references': [row(n, (repo/n).read_bytes()) for n in REFS],
        'files': [row(n, b) for n, b in sorted(files.items())]}
    validate(record, files, repo)
    destination = repo/PREFIX/'evidence.zip'
    require(not destination.exists(), 'Preserve previous evidence collections')
    destination.parent.mkdir(parents=True, exist_ok=True)
    raw = archive_bytes(files); destination.write_bytes(raw)
    record['archive'] = row(PREFIX+'/evidence.zip', raw)
    (repo/(PREFIX+'-evidence.json')).write_bytes(encoded(record))
    print('LIBPNG_51_DEFAULT_RUNTIME_COLLECTED ctest=12 candidates=4 actual_package_consumers=8', flush=True)


def verify(repo, require_artifacts):
    record = json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    raw = (repo/PREFIX/'evidence.zip').read_bytes()
    require(record['archive'] == row(PREFIX+'/evidence.zip', raw), 'Durable runtime evidence ZIP differs')
    files = unpack(raw)
    validate(record, files, repo)
    if require_artifacts:
        for platform in ['windows', 'linux']:
            for candidate in json.loads(files[platform+'/packages.json'])['packages']:
                data = (repo/candidate['path']).read_bytes()
                require(row(candidate['path'], data) == {k: candidate[k] for k in ['path', 'bytes', 'sha256']}, 'Final external candidate bytes differ')
                require([row(n, b) for n, b in sorted(unpack(data).items())] == candidate['entries'], 'Final external native/notice metadata differs')
    rejected = 0
    def negative(change_record=None, change_files=None):
        nonlocal rejected
        r, f = copy.deepcopy(record), dict(files)
        if change_record:
            change_record(r)
        if change_files:
            change_files(f)
            r['files'] = [row(n, b) for n, b in sorted(f.items())]
        try:
            validate(r, f, repo)
        except (ValueError, KeyError, StopIteration, IndexError):
            rejected += 1
            return
        raise ValueError('Semantic tampering fixture accepted')
    for key in LIMITS:
        negative(lambda r, key=key: r['limits'].__setitem__(key, True))
    for key in COVERAGE:
        negative(lambda r, key=key: r['coverage'].__setitem__(key, False))
    negative(lambda r: r.__setitem__('buildBaseCommit', '0'*40))
    negative(lambda r: r['managed'].__setitem__('sha256', '0'*64))
    def mutate(name, action):
        def changed(f):
            value = json.loads(f[name]); action(value); f[name] = encoded(value)
        return changed
    negative(change_files=mutate('linux/build/build.json', lambda v: v['steps'][0].__setitem__('exitCode', 1)))
    negative(change_files=mutate('windows/build/libpng-probe/probe.stdout.json', lambda v: v.__setitem__('lifecycleContractFailures', 1)))
    negative(change_files=mutate('linux/flow.json', lambda v: v.__setitem__('patchCount', 2)))
    negative(change_files=mutate('windows/consumers/execution.json', lambda v: v.__setitem__('producerIsolationClaimed', True)))
    negative(change_files=mutate('linux/consumers/execution.json', lambda v: v.__setitem__('compilerAbsent', False)))
    negative(change_files=mutate('windows/consumers/execution.json', lambda v: v['runs'][0]['cacheArchives'][0].__setitem__('sha256', '0'*64)))
    negative(change_files=lambda f: f.__setitem__('linux/build/build-binding/pngrutil.object', b'forged'))
    negative(change_files=lambda f: f.__setitem__('windows/history.log', b'not executed'))
    print('LIBPNG_51_DEFAULT_RUNTIME_EVIDENCE_OK platforms=2 ctest=12 actual_library_decodes=6 detached_states=6 candidates=4 package_consumers=8 negative_fixtures='+str(rejected)+' publication=false', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    parser.add_argument('--collect-root', type=Path)
    parser.add_argument('--require-artifacts', action='store_true')
    args = parser.parse_args()
    repository = args.repository_root.resolve()
    if args.collect_root:
        collect(repository, args.collect_root.resolve())
    else:
        verify(repository, args.require_artifacts)
