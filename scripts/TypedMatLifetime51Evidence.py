"""Measure and verify exact-package MatView facts on seven matching Windows CLR versions."""
import argparse
import copy
from datetime import datetime, timezone
import hashlib
import io
import json
import os
from pathlib import Path, PureWindowsPath
import re
import shutil
import subprocess
import time
import zipfile

PREFIX = 'packaging/performance/typed-mat-package-lifetime-5.1.0'
FRAMEWORKS = ['netcoreapp3.1', 'net5.0', 'net6.0', 'net7.0', 'net8.0', 'net9.0', 'net10.0']
VERSIONS = ['3.1.32', '5.0.17', '6.0.36', '7.0.20', '8.0.31', '9.0.20', '10.0.12']
IMPLEMENTATION = '5b9b1e43ce7dfcea34f4d92dc5cd95f5950fd035'
CASES = [
    'TypedViewReadsWritesAndCopiesRegisteredPixelsWhenNativeRuntimeIsAvailable',
    'TypedViewSupportsRowsOfNonContinuousRoiWhenNativeRuntimeIsAvailable',
    'TypedViewRejectsUnregisteredAndMismatchedTypesWhenNativeRuntimeIsAvailable',
    'TypedViewAndOwnerDisposalInvalidateFutureAccessWhenNativeRuntimeIsAvailable',
    'TypedViewDoesNotAllowMatrixHeaderChangesWhenNativeRuntimeIsAvailable',
    'TypedViewCloneAndMatCopyPreserveTheViewedRoiWhenNativeRuntimeIsAvailable',
    'TypedViewCopyToValidatesDestinationBeforeNativeRuntimeWhenNativeRuntimeIsAvailable',
    'ReadOnlyTypedViewReadsAndCopiesWithoutWriteSurfaceWhenNativeRuntimeIsAvailable',
    'ReadOnlyTypedViewRejectsDisposedOwnerAndHeaderChangesWhenNativeRuntimeIsAvailable']
TEST_INPUTS = ['tests/OpenCvSharp.Tests/Core/MatViewTests.cs', 'tests/OpenCvSharp.Tests/TestEnvironment.cs']
OWN = ['scripts/Measure-TypedMat51PackageLifetime.ps1', 'scripts/TypedMatLifetime51Evidence.py',
       'scripts/fixtures/typed-mat-lifetime51/Consumer.csproj', 'scripts/fixtures/typed-mat-lifetime51/Program.cs', PREFIX + '.schema.json']
DEPENDENCIES = [('xunit.assert', '2.9.3', 'lib/netstandard1.1/xunit.assert.dll'),
                ('xunit.extensibility.core', '2.9.3', 'lib/netstandard1.1/xunit.core.dll'),
                ('xunit.abstractions', '2.0.3', 'lib/netstandard2.0/xunit.abstractions.dll')]
LIMITS = dict.fromkeys(['stablePromotionAllowed', 'activeSupportPromoted', 'crossRidExecutionClaimed',
                       'eolFrameworkSupportAdded', 'nativeRebuilt', 'newProductPackageBuilt',
                       'longRunningLeakAbsenceProven', 'publicationAllowed'], False)


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def row(path, raw):
    return dict(path=path, bytes=len(raw), sha256=sha(raw))


def canonical(raw):
    return (raw.decode('utf-8-sig').replace('\r\n', '\n').replace('\r', '\n').rstrip() + '\n').encode()


def git(repo, *args):
    return subprocess.check_output(['git', '-C', str(repo), *args])


def target(tfm):
    return '.NETCoreApp,Version=v' + ('3.1' if tfm == 'netcoreapp3.1' else tfm[3:])


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + '\n', encoding='utf-8', newline='\n')


def run(command, directory, log, env=None):
    started = datetime.now(timezone.utc).isoformat()
    before = time.monotonic()
    with log.open('wb') as stream:
        process = subprocess.run(command, cwd=directory, env=env, stdout=stream, stderr=subprocess.STDOUT, timeout=240)
    result = dict(command=command, exitCode=process.returncode, startedAt=started,
                  endedAt=datetime.now(timezone.utc).isoformat(), elapsedSeconds=round(time.monotonic()-before, 3))
    write_json(log.with_suffix('.execution.json'), result)
    require(process.returncode == 0, 'Actual command failed; retain log: ' + str(log))
    return result


def package_identity(repo, package):
    avif = json.loads((repo/'packaging/codec/avif-icc-5.1.0-evidence.json').read_bytes())
    require(avif['implementationCommit'] == IMPLEMENTATION, 'Current package implementation binding differs')
    require(len(package) == 11926474 and sha(package) == 'b72f73c76c433a1655163cbb37271bc2203be06871025e3649bd260e15b76123',
            'Use the unchanged delivered AVIF/current-managed package')
    with zipfile.ZipFile(io.BytesIO(package)) as z:
        validate_nuspec(z.read('JYPPX.OpenCV.CSharp.API.nuspec'))


def validate_nuspec(raw):
    from xml.etree import ElementTree as E
    root = E.fromstring(raw)
    ns = {'n':'http://schemas.microsoft.com/packaging/2012/06/nuspec.xsd'}
    metadata = root.find('n:metadata', ns)
    require(metadata.find('n:id', ns).text == 'JYPPX.OpenCV.CSharp.API' and metadata.find('n:version', ns).text == '5.1.0'
            and metadata.find('n:repository', ns).attrib['commit'] == IMPLEMENTATION, 'Exact delivered package source metadata required')


def validate(record, files, repo):
    require(record['schemaVersion'] == 1 and record['status'] == 'verified-seven-tfm-package-lifetime' and record['limits'] == LIMITS,
            'Measured scope must remain conditional preview on Windows x64')
    require(record['frameworks'] == FRAMEWORKS and record['cases'] == CASES and record['configuration'] == 'Release', 'Exact framework/case scope required')
    commit = record['managedSourceCommit']
    require(re.fullmatch('[0-9a-f]{40}', commit) and record['managedImplementationCommit'] == IMPLEMENTATION, 'Managed source identity required')
    subprocess.run(['git', '-C', str(repo), 'merge-base', '--is-ancestor', commit, 'HEAD'], check=True, capture_output=True)
    if (repo/'packaging/codec/jp2-icc-5.1.0-evolution.json').is_file():
        from ManagedPreflight51History import assert_historical_managed, previous, transition
        history=transition(repo)
        for origin in [commit, IMPLEMENTATION]:assert_historical_managed(repo,origin)
        measured=lambda n:previous(repo,n,(repo/n).read_bytes(),history)
    else:
        for origin in [commit, IMPLEMENTATION]:
            require(not git(repo, 'diff', '--name-only', origin, '--', 'Directory.Build.props', 'src/OpenCvSharp', 'tests/OpenCvSharp.Tests').strip(),
                    'Current managed source/tests differ from the measured package implementation')
        measured=lambda n:(repo/n).read_bytes()
    require(record['generatorInputs'] == [row(n, canonical(measured(n))) for n in OWN], 'Executed measurement tooling differs')
    require(record['files'] == [row(n, raw) for n, raw in sorted(files.items())], 'Raw proof inventory differs')
    for name in OWN + TEST_INPUTS:
        require(files['source/'+name] == canonical(measured(name)), 'Executed harness/test source differs: ' + name)
    require(record['testInputs'] == [row(n, files['source/'+n]) for n in TEST_INPUTS], 'Original test source binding differs')
    build = json.loads((repo/'packaging/runtime/opencv-5.1.0-source-build-evidence.json').read_bytes())
    native = [dict(name=x['name'], bytes=x['length'], sha256=x['sha256']) for x in next(p for p in build['wrapperProfiles'] if p['profile']=='full')['dlls']]
    native.sort(key=lambda x: x['name'])
    require(len(native) == 43 and record['nativePayload'] == native and record['nativeBuildSourceCommit'] == build['sourceCommit'], 'Preserve original native build and exact 43-DLL inventory')
    historical = json.loads((repo/'packaging/performance/typed-mat-native-lifetime-evidence-5.1.0.json').read_bytes())
    require(record['nativeArchive'] == historical['artifact'], 'Original native archive binding differs')
    require(record['managedPackage'] == dict(path='artifacts/avif-icc51/packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg', bytes=11926474,
            sha256='b72f73c76c433a1655163cbb37271bc2203be06871025e3649bd260e15b76123'), 'Delivered managed package binding differs')
    package = files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg']
    package_identity(repo, package)
    with zipfile.ZipFile(io.BytesIO(package)) as z:
        require(z.testzip() is None, 'Delivered package CRC differs')
        original_entries = [row(n, z.read(n)) for n in sorted(z.namelist())]
        for framework in FRAMEWORKS:
            require(files[framework+'/JYPPX.OpenCV.CSharp.API.dll'] == z.read('lib/'+framework+'/JYPPX.OpenCV.CSharp.API.dll'),
                    'Consumer assembly must equal the unchanged delivered package bytes')
    package_entries = json.loads(files['package/entries.json'])
    require(package_entries == original_entries, 'Original package entry digests differ')
    require(len(package_entries) == 36 and len({x['path'] for x in package_entries}) == 36, 'Original package entry manifest required')
    validate_nuspec(files['package/JYPPX.OpenCV.CSharp.API.nuspec'])
    require(next(x for x in package_entries if x['path'] == 'JYPPX.OpenCV.CSharp.API.nuspec') ==
            row('JYPPX.OpenCV.CSharp.API.nuspec', files['package/JYPPX.OpenCV.CSharp.API.nuspec']), 'Original package source metadata bytes differ')
    for dependency, spec in zip(record['assertionDependencies'], DEPENDENCIES):
        name, version, entry = spec
        require(dependency['id'] == name and dependency['version'] == version and dependency['entry'] == entry,
                'Use existing xUnit assertions; do not substitute an assertion shim')
        raw = files['dependencies/'+Path(entry).name]
        require(dependency['assembly'] == row(Path(entry).name, raw), 'Actual xUnit assertion assembly differs')
        packed = files['dependencies/'+name+'.'+version+'.nupkg']
        require(dependency['package'] == row(name+'.'+version+'.nupkg', packed), 'Original assertion package binding differs')
        with zipfile.ZipFile(io.BytesIO(packed)) as z:
            require(z.testzip() is None and z.read(entry) == raw, 'Assertions must equal original package bytes')
    require(len(record['assertionDependencies']) == 3 and len(record['consumers']) == 7, 'Seven actual consumers and three assertion dependencies required')
    for entry, framework, version in zip(record['consumers'], FRAMEWORKS, VERSIONS):
        prefix = framework+'/'
        raw = files[prefix+'result.json']
        result = json.loads(raw)
        require(entry == dict(framework=framework, runtime=version, result=row(prefix+'result.json', raw)), 'Consumer summary differs from raw process result')
        require(result['framework'] == framework and result['runtime'] == version and result['targetFramework'] == target(framework)
                and result['architecture'] == 'X64' and result['status'] == 'passed' and result['openCvVersion'] == '5.1.0' and result['nativeAbiVersion'] == 1,
                'Wrong TFM/CLR/architecture/OpenCV/ABI')
        require(result['frameworkDescription'] in ['.NET '+version, '.NET Core '+version]
                and PureWindowsPath(result['corelibPath']).parts[-3:] == ('Microsoft.NETCore.App', version, 'System.Private.CoreLib.dll'), 'Exact matching shared CLR required')
        require(result['total'] == result['executed'] == result['passed'] == 9 and result['failed'] == result['skipped'] == 0
                and result['nativeSmokeEnabled'] is True and result['testRunner'] == 'direct-invocation-of-unchanged-xunit-facts', 'All nine original test bodies must run')
        require([x['name'] for x in result['cases']] == CASES and all(x['outcome'] == 'passed' and x['elapsedTicks'] >= 0 for x in result['cases']), 'Original case inventory/outcomes differ')
        api = files[prefix+'JYPPX.OpenCV.CSharp.API.dll']
        api_row = next(x for x in package_entries if x['path'] == 'lib/'+framework+'/JYPPX.OpenCV.CSharp.API.dll')
        require(api_row == row(api_row['path'], api) and result['apiSha256'] == sha(api), 'Exact package TFM assembly required')
        require(PureWindowsPath(result['apiPath']).parent == PureWindowsPath(result['nativePayload'][0]['path']).parent, 'Actual managed and native loader directories differ')
        require([{k:x[k] for k in ['name','bytes','sha256']} for x in result['nativePayload']] == native, 'Actual loaded native closure differs')
        require(all(PureWindowsPath(x['path']).parent == PureWindowsPath(result['apiPath']).parent for x in result['nativePayload']), 'No outside native DLL resolution allowed')
        core = files[prefix+'System.Private.CoreLib.dll.sha256'].decode().strip()
        require(result['corelibSha256'] == core and re.fullmatch('[0-9a-f]{64}', core), 'Actual CLR binary digest required')
        runtime_config = json.loads(files[prefix+'Consumer.runtimeconfig.json'])['runtimeOptions']
        require(runtime_config['tfm'] == framework and runtime_config['framework'] == dict(name='Microsoft.NETCore.App', version=version)
                and runtime_config['rollForward'] == 'Disable', 'Runtime roll-forward must be disabled')
        stdout = files[prefix+'run.log'].decode('utf-8-sig')
        require(re.findall(r'^CASE_START ([^\r\n]+)', stdout, re.M) == CASES and re.findall(r'^CASE_PASS ([^\r\n]+)', stdout, re.M) == CASES
                and stdout.count('TYPED_MAT_PACKAGE_LIFETIME_OK framework='+framework+' runtime='+version+' passed=9 skipped=0 native=43') == 1, 'Actual ordered process case markers required')
        for stage in ['restore', 'build', 'run']:
            execution = json.loads(files[prefix+stage+'.execution.json'])
            require(execution['exitCode'] == 0 and execution['elapsedSeconds'] >= 0
                    and datetime.fromisoformat(execution['startedAt']) <= datetime.fromisoformat(execution['endedAt']), 'Actual successful build/run execution required')
        build_log = files[prefix+'build.log'].decode('utf-8-sig')
        require('Build succeeded.' in build_log and '0 Error(s)' in build_log, 'Actual Release consumer build required')
        args = json.loads(files[prefix+'input.json'])
        require(args == dict(framework=framework, runtime=version, targetFramework=target(framework), corelibPath=result['corelibPath'],
                apiSha256=sha(api), cases=CASES, nativePayload=native), 'Executed process expectations differ')
    require(record['runner']['os'] == 'Windows' and record['runner']['architecture'] == 'x64'
            and record['runner']['dotnetSdk'] == files['environment/dotnet-sdk.txt'].decode().strip(), 'Actual measurement runner required')


def measure(repo, work, managed, native_archive):
    require(os.name == 'nt', 'Windows x64 measurement required')
    require(not work.exists(), 'Use a new WorkDirectory; never overwrite previous execution attempts')
    work.mkdir(parents=True)
    evidence = work/'evidence'
    evidence.mkdir()
    require(not git(repo, 'status', '--porcelain', '--', 'src/OpenCvSharp', 'tests/OpenCvSharp.Tests').strip(), 'Commit product source before measurement')
    commit = git(repo, 'rev-parse', 'HEAD').decode().strip()
    require(not git(repo, 'diff', '--name-only', IMPLEMENTATION, '--', 'Directory.Build.props', 'src/OpenCvSharp', 'tests/OpenCvSharp.Tests').strip(), 'Use the measured delivered package implementation')
    managed_raw = managed.read_bytes()
    package_identity(repo, managed_raw)
    native_raw = native_archive.read_bytes()
    historical = json.loads((repo/'packaging/performance/typed-mat-native-lifetime-evidence-5.1.0.json').read_bytes())
    require(len(native_raw) == historical['artifact']['bytes'] and sha(native_raw) == historical['artifact']['sha256'], 'Original native artifact differs')
    build = json.loads((repo/'packaging/runtime/opencv-5.1.0-source-build-evidence.json').read_bytes())
    native = sorted([dict(name=x['name'], bytes=x['length'], sha256=x['sha256']) for x in next(p for p in build['wrapperProfiles'] if p['profile']=='full')['dlls']], key=lambda x:x['name'])
    with zipfile.ZipFile(io.BytesIO(native_raw)) as z:
        require(z.testzip() is None, 'Native artifact CRC differs')
        native_files = {x['name']:z.read('opencv-5.1.0-win-x64/full/'+x['name']) for x in native}
    require(all(row(x['name'], native_files[x['name']]) == dict(path=x['name'], bytes=x['bytes'], sha256=x['sha256']) for x in native), 'Native artifact/source build inventory differs')
    for name in OWN + TEST_INPUTS:
        path = evidence/'source'/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(canonical((repo/name).read_bytes()))
    dependency_rows = []
    (evidence/'dependencies').mkdir()
    for name, version, entry in DEPENDENCIES:
        nupkg = Path(os.environ['USERPROFILE'])/'.nuget/packages'/name/version/(name+'.'+version+'.nupkg')
        packed = nupkg.read_bytes()
        with zipfile.ZipFile(io.BytesIO(packed)) as z:
            raw = z.read(entry)
        (evidence/'dependencies'/Path(entry).name).write_bytes(raw)
        (evidence/'dependencies'/nupkg.name).write_bytes(packed)
        dependency_rows.append(dict(id=name, version=version, entry=entry, assembly=row(Path(entry).name, raw), package=row(nupkg.name, packed)))
    dotnet = shutil.which('dotnet')
    require(dotnet is not None, 'dotnet x64 host required')
    (evidence/'environment').mkdir()
    (evidence/'environment/dotnet-runtimes.txt').write_bytes(subprocess.check_output([dotnet, '--list-runtimes']))
    (evidence/'environment/dotnet-sdk.txt').write_bytes(subprocess.check_output([dotnet, '--version']))
    runtime_text = (evidence/'environment/dotnet-runtimes.txt').read_text(encoding='utf-8-sig')
    consumer_rows = []
    with zipfile.ZipFile(io.BytesIO(managed_raw)) as z:
        require(z.testzip() is None, 'Managed package CRC differs')
        write_json(evidence/'package/entries.json', [row(n, z.read(n)) for n in sorted(z.namelist())])
        (evidence/'package/JYPPX.OpenCV.CSharp.API.nuspec').write_bytes(z.read('JYPPX.OpenCV.CSharp.API.nuspec'))
        (evidence/'package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg').write_bytes(managed_raw)
        for framework, version in zip(FRAMEWORKS, VERSIONS):
            print('TYPED_MAT_MEASURE_START framework='+framework+' runtime='+version, flush=True)
            match = re.search(r'^Microsoft.NETCore.App '+re.escape(version)+r' \[([^\]]+)\]\r?$', runtime_text, re.M)
            require(match is not None, 'Matching shared CLR must already be installed: '+version)
            corelib = Path(match[1])/version/'System.Private.CoreLib.dll'
            directory = work/framework
            directory.mkdir()
            for source_name, destination in [('scripts/fixtures/typed-mat-lifetime51/Consumer.csproj','Consumer.csproj'),
                    ('scripts/fixtures/typed-mat-lifetime51/Program.cs','Program.cs'), (TEST_INPUTS[0],'MatViewTests.cs'),(TEST_INPUTS[1],'TestEnvironment.cs')]:
                (directory/destination).write_bytes((evidence/'source'/source_name).read_bytes())
            dependencies = directory/'dependencies'
            dependencies.mkdir()
            api = z.read('lib/'+framework+'/JYPPX.OpenCV.CSharp.API.dll')
            (dependencies/'JYPPX.OpenCV.CSharp.API.dll').write_bytes(api)
            for _, _, path in DEPENDENCIES:
                (dependencies/Path(path).name).write_bytes((evidence/'dependencies'/Path(path).name).read_bytes())
            out = evidence/framework
            out.mkdir()
            props = ['-p:MeasuredFramework='+framework, '-p:MeasuredRuntime='+version]
            build_env = dict(os.environ, DOTNET_CLI_UI_LANGUAGE='en-US')
            run([dotnet, 'restore', 'Consumer.csproj', *props], directory, out/'restore.log', build_env)
            run([dotnet, 'build', 'Consumer.csproj', '-c', 'Release', '--no-restore', *props], directory, out/'build.log', build_env)
            binary = directory/'bin/Release'/framework
            for name, raw in native_files.items():
                (binary/name).write_bytes(raw)
            require((binary/'JYPPX.OpenCV.CSharp.API.dll').read_bytes() == api, 'Consumer output assembly differs from exact package')
            expectations = dict(framework=framework, runtime=version, targetFramework=target(framework), corelibPath=str(corelib),
                                apiSha256=sha(api), cases=CASES, nativePayload=native)
            write_json(out/'input.json', expectations)
            env = dict(os.environ, OPENCV_CSHARP_NATIVE_SMOKE='1', DOTNET_ROLL_FORWARD='Disable', DOTNET_MULTILEVEL_LOOKUP='0')
            for key in ['DOTNET_STARTUP_HOOKS','DOTNET_ADDITIONAL_DEPS','DOTNET_SHARED_STORE']:
                env.pop(key, None)
            run([dotnet, str(binary/'Consumer.dll'), str(out/'input.json'), str(out/'result.json')], binary, out/'run.log', env)
            (out/'JYPPX.OpenCV.CSharp.API.dll').write_bytes(api)
            (out/'System.Private.CoreLib.dll.sha256').write_text(sha(corelib.read_bytes())+'\n', encoding='utf-8')
            for name in ['Consumer.runtimeconfig.json', 'Consumer.deps.json', 'Consumer.dll']:
                shutil.copyfile(binary/name, out/name)
            result_raw = (out/'result.json').read_bytes()
            consumer_rows.append(dict(framework=framework, runtime=version, result=row(framework+'/result.json', result_raw)))
            print('TYPED_MAT_MEASURE_PASS framework='+framework+' passed=9 skipped=0', flush=True)
    files = {p.relative_to(evidence).as_posix():p.read_bytes() for p in evidence.rglob('*') if p.is_file()}
    record = {'$schema':Path(PREFIX).name+'.schema.json', 'schemaVersion':1, 'status':'verified-seven-tfm-package-lifetime',
              'managedSourceCommit':commit, 'managedImplementationCommit':IMPLEMENTATION, 'nativeBuildSourceCommit':build['sourceCommit'],
              'configuration':'Release', 'frameworks':FRAMEWORKS, 'cases':CASES,
              'runner':dict(os='Windows', architecture='x64', dotnetSdk=files['environment/dotnet-sdk.txt'].decode().strip()),
              'generatorInputs':[row(n, files['source/'+n]) for n in OWN], 'testInputs':[row(n, files['source/'+n]) for n in TEST_INPUTS],
              'managedPackage':row('artifacts/avif-icc51/packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg', managed_raw),
              'nativeArchive':historical['artifact'], 'nativePayload':native, 'assertionDependencies':dependency_rows,
              'consumers':consumer_rows, 'files':[row(n,b) for n,b in sorted(files.items())], 'limits':LIMITS,
              'limitations':['Seven matching historical/current CLR versions on local Windows x64; EOL runtime execution does not add ongoing framework support.',
                             'Existing xUnit Fact bodies are invoked directly with the original xUnit assertions; this is not a VSTest/TRX run.',
                             'The delivered managed package and original 43-DLL Full native artifact are reused unchanged; conditional preview, cross-RID, long-running leak review and publication boundaries remain.']}
    validate(record, files, repo)
    archive_path = repo/(PREFIX+'/evidence.zip')
    archive_path.parent.mkdir(parents=True, exist_ok=True)
    require(not archive_path.exists() and not (repo/(PREFIX+'.json')).exists(), 'Preserve previous evidence; refresh through a separate reviewed record')
    with zipfile.ZipFile(archive_path, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, raw in sorted(files.items()):
            info = zipfile.ZipInfo(name, (2000, 1, 1, 0, 0, 0)); info.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(info, raw)
    record['archive'] = row(PREFIX+'/evidence.zip', archive_path.read_bytes())
    write_json(repo/(PREFIX+'.json'), record)
    print('TYPED_MAT_PACKAGE_LIFETIME_MEASURED frameworks=7 cases=63 skipped=0', flush=True)


def verify(repo):
    record = json.loads((repo/(PREFIX+'.json')).read_bytes())
    archive = (repo/(PREFIX+'/evidence.zip')).read_bytes()
    require(record['archive'] == row(PREFIX+'/evidence.zip', archive), 'Raw proof archive digest differs')
    with zipfile.ZipFile(io.BytesIO(archive)) as z:
        require(z.testzip() is None and len(z.namelist()) == len(set(z.namelist())), 'Archive CRC or duplicate path differs')
        files = {n:z.read(n) for n in z.namelist()}
    validate(record, files, repo)
    fixtures = []
    def negative(label, mutate_record=None, mutate_files=None):
        altered_record = copy.deepcopy(record)
        altered_files = dict(files)
        if mutate_record:
            mutate_record(altered_record)
        if mutate_files:
            mutate_files(altered_files)
            altered_record['files'] = [row(n,b) for n,b in sorted(altered_files.items())]
            for entry in altered_record['consumers']:
                n = entry['framework']+'/result.json'
                entry['result'] = row(n, altered_files[n])
        try:
            validate(altered_record, altered_files, repo)
        except (ValueError, KeyError, StopIteration, subprocess.CalledProcessError):
            fixtures.append(label)
            return
        raise ValueError('Semantic negative accepted: '+label)
    def result_mutation(key, value):
        def change(f):
            path = FRAMEWORKS[0]+'/result.json'
            value_json = json.loads(f[path]); value_json[key] = value
            f[path] = (json.dumps(value_json)+'\n').encode()
        return change
    for flag in LIMITS:
        negative('promotion-'+flag, lambda r, flag=flag:r['limits'].__setitem__(flag, True))
    negative('missing-framework', lambda r:r['consumers'].pop())
    negative('duplicate-framework', lambda r:r['consumers'].__setitem__(0, r['consumers'][1]))
    negative('package-digest', lambda r:r['managedPackage'].__setitem__('sha256', '0'*64))
    negative('native-source', lambda r:r.__setitem__('nativeBuildSourceCommit', IMPLEMENTATION))
    for key, value in [('runtime','10.0.12'),('targetFramework',target('net10.0')),('skipped',1),('executed',0),
                       ('nativeSmokeEnabled',False),('apiSha256','0'*64),('nativeAbiVersion',2),('openCvVersion','5.0.0'),('cases',[])]:
        negative('result-'+key, mutate_files=result_mutation(key,value))
    def altered_path(f):
        path = FRAMEWORKS[0]+'/result.json'; result = json.loads(f[path]); result['nativePayload'][0]['path']='C:\\outside\\JYPPX.OpenCV.Native.dll'
        f[path] = json.dumps(result).encode()
    negative('external-native-loader-path', mutate_files=altered_path)
    negative('missing-case-marker', mutate_files=lambda f:f.__setitem__(FRAMEWORKS[0]+'/run.log', b'No tests executed\n'))
    def roll_forward(f):
        path = FRAMEWORKS[0]+'/Consumer.runtimeconfig.json'; value=json.loads(f[path]); value['runtimeOptions']['rollForward']='Major'; f[path]=json.dumps(value).encode()
    negative('runtime-roll-forward', mutate_files=roll_forward)
    negative('replaced-xunit', mutate_files=lambda f:f.__setitem__('dependencies/xunit.assert.dll', b'assertion shim'))
    negative('replaced-package', mutate_files=lambda f:f.__setitem__('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg', b'wrong package'))
    negative('replaced-managed-assembly', mutate_files=lambda f:f.__setitem__(FRAMEWORKS[0]+'/JYPPX.OpenCV.CSharp.API.dll', b'wrong assembly'))
    print('TYPED_MAT_PACKAGE_LIFETIME_EVIDENCE_OK frameworks=7 cases=63 skipped=0 negative_fixtures='+str(len(fixtures)), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    parser.add_argument('--measure', type=Path)
    parser.add_argument('--managed-package', type=Path)
    parser.add_argument('--native-archive', type=Path)
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    if args.measure:
        managed = args.managed_package if args.managed_package.is_absolute() else repo/args.managed_package
        native_archive = args.native_archive if args.native_archive.is_absolute() else repo/args.native_archive
        measure(repo, args.measure.resolve(), managed, native_archive)
    else:
        verify(repo)
