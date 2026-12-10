"""Verify candidate-package CPU detection, immutable historical native bytes, and exact source evolution."""
import argparse, base64, copy, hashlib, io, json, zipfile
import xml.etree.ElementTree as ET
from functools import lru_cache
from pathlib import Path
from DnnDetection51History import (BASE, IMPLEMENTATION, PREFIX, PRODUCT, SCOPES, OWN, CONSUMER, REFERENCES,
    LIMITS, canonical, sha, row, git, snapshot, current_sources, transition, require)

MODERN = ['netcoreapp3.1','net5.0','net6.0','net7.0','net8.0','net9.0','net10.0']
LEGACY = ['net46','net461','net462','net47','net471','net472','net48','net481']
WINDOWS = dict(zip(MODERN, ['3.1.32','5.0.17','6.0.36','7.0.20','8.0.31','9.0.20','10.0.12']))
LINUX = {'net8.0':'8.0.34','net10.0':'10.0.12'}
FIXTURE = 'tests/OpenCvSharp.Tests/Dnn/Fixtures/detection-identity.onnx.base64'
FIXTURE_SHA = '87975597041939f9fea5dccc9728c42e40c82d851cefb04607d32eae73d3f235'
PACKAGE = 'package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg'
COVERAGE = dict(managedFrameworks=15, modernFrameworks=7, legacyFrameworks=8, addedTypes=7, addedMembers=38,
 managedPublicTypes=671, managedPublicMembers=7136, namespaces=41, nativeAbiVersion=1,
 windowsConsumers=14, linuxConsumers=4, fullConsumers=9, miniNegativeConsumers=9, successfulInferences=342,
 detectionComparisons=792, malformedBatchesRejected=108, equalElementShapeRejections=9, nmsPolicyChecks=27, loadedNativeFiles=225, isolatedCacheArchives=36,
 detectionTestsPerExecution=27, dnnTestsPerExecution=90, iouUpperBoundRegressionTestsPerExecution=1, packageTestExecutions=8,
 regressionIncludesDetection=True)
NATIVE_SOURCE = dict(windows=dict(sourceCommit='2b3942afbf7da13bb6526cd9146699acc734bf64', hostedRun=48233730659),
 linux=dict(baseCommit='848854416a20954645a02cc3a51d0f3ac5ed04a4', worktreeInputsIncluded=True))

@lru_cache(maxsize=64)
def historical(repo, revision, name):
    return canonical(git(repo,'show',revision+':'+name))

@lru_cache(maxsize=8)
def unpack(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require(len(z.namelist()) == len(set(z.namelist())) and z.testzip() is None, 'Unique CRC-valid archive entries required')
        return {n:z.read(n) for n in z.namelist() if not n.endswith('/')}

def originals(repo):
    result = {}
    for platform, name in zip(['windows','linux'], REFERENCES):
        raw = (repo/name).read_bytes()
        require(canonical(raw) == historical(repo,BASE,name), 'Original async receipt identity changed')
        record = json.loads(raw)
        archive = (repo/record['archive']['path']).read_bytes()
        require(row(record['archive']['path'],archive) == record['archive'], 'Original async proof archive changed')
        result[platform] = (record,unpack(archive))
    return result

def validate_measurement(record, files, repo):
    require(record['schemaVersion'] == 1 and record['status'] == 'verified-cpu-onnx-detection-preview' and
            record['baselineCommit'] == BASE and record['implementationCommit'] == IMPLEMENTATION and
            record['coverage'] == COVERAGE and record['limits'] == LIMITS and record['nativeSource'] == NATIVE_SOURCE,
            'Detection identity, coverage or limits differ')
    require(record['files'] == [row(n,b) for n,b in sorted(files.items())], 'Detection proof inventory differs')
    require(record['historicalReferences'] == [row(n,canonical((repo/n).read_bytes())) for n in REFERENCES], 'Original native reference identities differ')
    for name in PRODUCT:
        require(files['source/'+name] == canonical((repo/name).read_bytes()) == historical(repo,IMPLEMENTATION,name),
                'Measured detection source differs: '+name)
    for name in OWN:
        require(files['review-tools/'+name] == canonical((repo/name).read_bytes()), 'Measured detection review input differs: '+name)
    for name in CONSUMER[:2]:
        require(files['review-tools/'+name] == historical(repo,IMPLEMENTATION,name), 'Consumer program differs from implementation')
    package = files[PACKAGE]
    contents = unpack(package)
    require(record['managedPackage'] == row(PACKAGE,package) and len(contents) == 36, 'Candidate managed package identity differs')
    frameworks = sorted(n.split('/')[1] for n in contents if n.startswith('lib/') and n.endswith('.dll'))
    require(frameworks == sorted(MODERN+LEGACY), 'Exactly fifteen package TFMs required')
    libraries = {t:contents['lib/'+t+'/JYPPX.OpenCV.CSharp.API.dll'] for t in frameworks}
    for tfm in frameworks:
        xml = contents['lib/'+tfm+'/JYPPX.OpenCV.CSharp.API.xml']
        require(b'T:JYPPX.OpenCvSharp.Dnn.DnnDetectionModel' in xml and b'T:JYPPX.OpenCvSharp.Dnn.DnnDetectionResult' in xml,
                'Detection public surface missing from packaged TFM '+tfm)
    old_signatures = set(n for n in historical(repo,BASE,'compatibility/managed-public-api.txt').decode().splitlines() if n.startswith(('TYPE|','MEMBER|')))
    api = files['source/compatibility/managed-public-api.txt']
    signatures = set(n for n in api.decode().splitlines() if n.startswith(('TYPE|','MEMBER|')))
    added = sorted(signatures-old_signatures)
    review = json.loads(files['api/additive-review.json'])
    require(not old_signatures-signatures and review == dict(baselineCommit=BASE, addedTypes=7, addedMembers=38, removed=[], added=added),
            'Exact additive API review required')
    require(sum(n.startswith('TYPE|') for n in added) == 7 and sum(n.startswith('MEMBER|') for n in added) == 38,
            'Only reviewed detection public types/members may be added')
    summary = json.loads(files['source/compatibility/managed-public-api-summary.json'])
    inventory = json.loads(files['source/compatibility/api-gap-inventory.json'])['baselines']['managed']
    require((summary['typeCount'],summary['memberCount'],summary['namespaceCount']) == (671,7136,41) and
            sha(api) == summary['baselineSha256'] == inventory['sha256'] and inventory['typeCount'] == 671 and inventory['memberCount'] == 7136,
            'API summary/inventory differs')
    require(b'types=671 members=7136 namespaces=41' in files['api/package-baseline-check.log'] and
            b'mode=check' in files['api/package-baseline-check.log'], 'Independent reflection check of the actual package API required')
    model = base64.b64decode(files['source/'+FIXTURE])
    require(len(model) == 190 and sha(model) == FIXTURE_SHA, 'Deterministic weight-free fixture differs')
    sbom = json.loads(files['spdx/managed.spdx.json']); pkg = sbom['packages'][0]
    require(record['candidateSpdx'] == row('spdx/managed.spdx.json',files['spdx/managed.spdx.json']) and
            IMPLEMENTATION in pkg['sourceInfo'] and pkg['checksums'] == [dict(algorithm='SHA256',checksumValue=sha(package))], 'Candidate SPDX source/package binding differs')
    inventory = {r['fileName'][2:]:r for r in sbom['files']}
    require(set(inventory) == set(contents), 'SPDX must inventory all package entries')
    hashes = []
    for name, data in contents.items():
        h = hashlib.sha1(data).hexdigest(); hashes.append(h)
        require({c['algorithm']:c['checksumValue'] for c in inventory[name]['checksums']} == {'SHA1':h,'SHA256':sha(data)}, 'SPDX entry digest differs')
    require(pkg['packageVerificationCode']['packageVerificationCodeValue'] == hashlib.sha1(''.join(sorted(hashes)).encode()).hexdigest(), 'SPDX verification code differs')
    units = json.loads(files['tests/execution.json'])
    require(len(units) == 8 and {(u['suite'],u['platform'],u['framework']) for u in units} ==
            {(s,p,t) for s in ['detection','dnn-regression'] for p in ['windows','linux'] for t in LINUX}, 'Eight package test executions required')
    for unit in units:
        label = unit['suite']+'-'+unit['platform']+'-'+unit['framework']
        tfm = unit['framework']; expected = 27 if unit['suite'] == 'detection' else 90
        trx = ET.fromstring(files['tests/'+label+'/tests.trx'])
        counters = next(trx.iter('{http://microsoft.com/schemas/VisualStudio/TeamTest/2010}Counters')).attrib
        results = list(trx.iter('{http://microsoft.com/schemas/VisualStudio/TeamTest/2010}UnitTestResult'))
        require(unit['exitCode'] == 0 and unit['nativeSmokeEnabled'] is True and unit['counters'] == counters and
                int(counters['total']) == int(counters['executed']) == int(counters['passed']) == expected and
                int(counters['failed']) == int(counters['notExecuted']) == 0 and len(results) == expected and
                all(r.attrib['outcome'] == 'Passed' for r in results), 'Actual package test outcome differs: '+label)
        require(sum(r.attrib.get('testName','').endswith('IouThresholdOneKeepsIdenticalFractionalBoxesAtLargeOriginalDimensions') for r in results)==1,
                'The IoU upper-bound regression must execute in every native package test suite')
        require(unit['packageSha256'] == sha(package) and unit['apiAssemblySha256'] == sha(libraries[tfm]) == sha(files['assemblies/'+tfm+'/JYPPX.OpenCV.CSharp.API.dll']) and
                unit['testAssemblySha256'] == sha(files['assemblies/'+tfm+'/OpenCvSharp.Tests.dll']), 'Test host must load exact candidate DLL')
        command = unit['command']
        require('dotnet' in command and 'vstest' in command and any('DnnDetectionModelTests' in a if unit['suite']=='detection' else 'FullyQualifiedName~.Dnn.' in a for a in command),
                'Actual DNN test command differs')
        if unit['platform'] == 'linux': require('OPENCV_CSHARP_NATIVE_SMOKE=1' in command and 'LD_LIBRARY_PATH=/evidence/linux-native' in command, 'Native Linux test environment missing')
    prior = originals(repo)
    executions = json.loads(files['consumers/execution.json'])
    wanted = {(p,k,t) for p,ts in [('windows',WINDOWS),('linux',LINUX)] for k in ['full','mini'] for t in ts}
    require(len(executions) == 18 and {(e['platform'],e['profile'],e['framework']) for e in executions} == wanted, 'All eighteen ordinary consumers required')
    native_packages = {}
    for platform, (old, proof) in prior.items():
        old_executions = json.loads(proof['consumers/execution.json'])
        for profile in ['full','mini']:
            caches = next(e for e in old_executions if e['profile']==profile)['cachedArchives']
            native_packages[(platform,profile)] = next(c['sha256'] for c in caches if 'runtime.' in c['path'])
    require(len(record['nativePackages']) == 4 and {(p['platform'],p['profile']) for p in record['nativePackages']} == set(native_packages) and
            all(p['sha256'] == native_packages[(p['platform'],p['profile'])] for p in record['nativePackages']), 'Exact original native package bytes required')
    normalize = lambda ns:{n['path'].replace('\\','/').split('/')[-1]:n['sha256'] for n in ns}
    loaded = 0
    for execution in executions:
        platform, profile, tfm = execution['platform'], execution['profile'], execution['framework']
        label = platform+'-'+profile+'-'+tfm
        out = json.loads(files['consumers/'+label+'/stdout.json'])
        config = json.loads(files['consumers/'+label+'/runtimeconfig.json'])['runtimeOptions']
        runtime = (WINDOWS if platform == 'windows' else LINUX)[tfm]
        require(execution['outputs'] == out and execution['sourceCommit'] == IMPLEMENTATION and execution['buildExitCode'] == execution['consumerExitCode'] == 0 and
                execution['nugetAudit'] == 'disabled-for-isolated-offline-feed', 'Actual consumer source/exit differs')
        tool = files['measurement-tool.raw.py']
        require(execution['measurementToolSha256'] == sha(tool) and canonical(tool) == files['review-tools/'+CONSUMER[-1]], 'Executed measurement tool differs')
        require(out['status'] == 'passed' and out['profile'] == profile and out['runtimeVersion'] == runtime and out['architecture'] == 'X64' and
                out['nativeOpenCvVersion'] == '5.1.0' and out['nativeAbiVersion'] == 1 and out['fixtureSha256'] == FIXTURE_SHA and
                out['consumerAssemblyName'] == 'DnnDetectionPreviewConsumer' and out['consumerSha256'] == sha(files['consumers/'+label+'/consumer.dll']) and
                out['apiSha256'] == sha(libraries[tfm]) and out['independentResults'] is True and out['originalImageCoordinates'] is True and out['stableApiPromoted'] is False and out['nativeRebuilt'] is False,
                'Actual consumer CLR/API/fixture/ABI identity differs')
        require(config['tfm'] == tfm and config['framework']['version'] == runtime and config['rollForward'] == 'Disable', 'Exact CLR with disabled roll-forward required')
        require(('Windows' in out['operatingSystem']) if platform=='windows' else ('Ubuntu 22.04.5' in out['operatingSystem']), 'Measured consumer OS differs')
        if profile == 'full':
            require((out['inferences'],out['detectionChecks'],out['rejectedBatches'],out['shapeRejections'],out['nmsPolicies'],out['missingDnnException']) == (38,88,12,1,3,None), 'Full CPU detection coverage differs')
        else:
            require((out['inferences'],out['detectionChecks'],out['rejectedBatches'],out['shapeRejections']) == (0,0,0,0) and out['nmsPolicies']==0 and out['missingDnnException'] in
                    ['System.EntryPointNotFoundException','JYPPX.OpenCvSharp.OpenCvException'], 'Mini omitted-DNN negative and core recovery required')
        reference = next(e for e in json.loads(prior[platform][1]['consumers/execution.json']) if e['profile']==profile)['outputs']['native']
        require(normalize(out['native']) == normalize(reference) and len(out['native']) == len(reference), 'Original loaded native cohort changed')
        loaded += len(out['native'])
        base = execution['consumerPath'].replace('\\','/').rsplit('/',1)[0]
        require(all(('/'+base+'/') in n['path'].replace('\\','/') for n in out['native']), 'Native libraries escaped isolated consumer output')
        require(len(execution['cachedArchives']) == 2 and sorted(c['sha256'] for c in execution['cachedArchives']) ==
                sorted([sha(package),native_packages[(platform,profile)]]), 'Isolated cached package identities differ')
    require(loaded == 225, 'Measured loaded native file count differs')
    audit=json.loads(files['audit/live-inputs.json'])
    require(audit['status']=='verified-live-before-cleanup' and audit['nativeFiles']==len(audit['loadedNativeFiles'])==225 and
            audit['cacheArchives']==len(audit['cachedArchives'])==36 and audit['managedPackageSha256']==sha(package) and
            audit['packageRepositoryCommit']==IMPLEMENTATION and audit['allFifteenFrameworks'] is True,
            'Independent live native/cache/package audit missing')
    require(sorted(n['sha256'] for n in audit['loadedNativeFiles'])==sorted(n['sha256'] for e in executions for n in e['outputs']['native']) and
            sorted(n['sha256'] for n in audit['cachedArchives'])==sorted(n['sha256'] for e in executions for n in e['cachedArchives']), 'Live module/archive audit differs from execution')

def collect(repo, work):
    files = {'source/'+n:canonical((repo/n).read_bytes()) for n in PRODUCT}
    files.update({'review-tools/'+n:canonical((repo/n).read_bytes()) for n in OWN})
    files[PACKAGE] = (work/'packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg').read_bytes()
    files['spdx/managed.spdx.json'] = (work/'spdx/managed.spdx.json').read_bytes()
    files['measurement-tool.raw.py'] = (repo/CONSUMER[-1]).read_bytes()
    files['api/package-baseline-check.log'] = (work/'package-api-check.log').read_bytes()
    files['audit/live-inputs.json'] = (work/'live-input-audit.json').read_bytes()
    old = {n for n in canonical(git(repo,'show',BASE+':compatibility/managed-public-api.txt')).decode().splitlines() if n.startswith(('TYPE|','MEMBER|'))}
    new = {n for n in files['source/compatibility/managed-public-api.txt'].decode().splitlines() if n.startswith(('TYPE|','MEMBER|'))}
    files['api/additive-review.json'] = (json.dumps(dict(baselineCommit=BASE,addedTypes=7,addedMembers=38,removed=sorted(old-new),added=sorted(new-old)),indent=2)+'\n').encode()
    units = json.loads((work/'package-unit-execution.json').read_bytes())
    files['tests/execution.json'] = (work/'package-unit-execution.json').read_bytes()
    for unit in units:
        label = unit['suite']+'-'+unit['platform']+'-'+unit['framework']
        files['tests/'+label+'/tests.trx'] = (work/unit['trxPath']).read_bytes()
        files['tests/'+label+'/stdout.log'] = (work/('package-tests-'+label+'.log')).read_bytes()
    for tfm in LINUX:
        for name in ['OpenCvSharp.Tests.dll','JYPPX.OpenCV.CSharp.API.dll']:
            files['assemblies/'+tfm+'/'+name] = (work/'test-build/bin/OpenCvSharp.Tests'/('release_'+tfm)/name).read_bytes()
    executions = json.loads((work/'package-consumers.json').read_bytes())
    files['consumers/execution.json'] = (work/'package-consumers.json').read_bytes()
    for execution in executions:
        label = execution['platform']+'-'+execution['profile']+'-'+execution['framework']
        for target, source in [('consumer.dll',work/execution['consumerPath']),
                ('runtimeconfig.json',(work/execution['consumerPath']).with_suffix('.runtimeconfig.json')),
                ('stdout.json',work/('consumer-'+label+'.stdout.json')),('stderr.log',work/('consumer-'+label+'.stderr.log'))]:
            files['consumers/'+label+'/'+target] = source.read_bytes()
    for name in ['pack.log','test-build-initial-error.log','test-build-final.log','api-generate.log','linux-container.json']:
        files['logs/'+name] = (work/name).read_bytes()
    natives = []
    for platform in ['windows','linux']:
        for profile in ['full','mini']:
            name = 'JYPPX.OpenCV.runtime.'+('win-x64' if platform=='windows' else 'linux-x64.preview')+('.mini' if profile=='mini' else '')
            name += '.'+('5.1.0' if platform=='windows' else '5.1.0-libpng.8488544')+'.nupkg'
            entry = row('feed/'+name,(work/'feed'/name).read_bytes());entry.update(platform=platform,profile=profile);natives.append(entry)
    record = dict(schemaVersion=1,status='verified-cpu-onnx-detection-preview',baselineCommit=BASE,implementationCommit=IMPLEMENTATION,
        managedSourceSet=snapshot(current_sources(repo)),managedPackage=row(PACKAGE,files[PACKAGE]),
        candidateSpdx=row('spdx/managed.spdx.json',files['spdx/managed.spdx.json']),nativePackages=natives,nativeSource=NATIVE_SOURCE,
        historicalReferences=[row(n,canonical((repo/n).read_bytes())) for n in REFERENCES],
        generatorInputs=[row(n,canonical((repo/n).read_bytes())) for n in OWN],files=[row(n,b) for n,b in sorted(files.items())],coverage=COVERAGE,limits=LIMITS)
    transition(repo,record,files)
    destination = repo/(PREFIX+'/evidence.zip');destination.parent.mkdir(parents=True,exist_ok=True)
    with zipfile.ZipFile(destination,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for name,data in sorted(files.items()):
            entry=zipfile.ZipInfo(name,(2000,1,1,0,0,0));entry.compress_type=zipfile.ZIP_DEFLATED;z.writestr(entry,data)
    record['archive'] = row(PREFIX+'/evidence.zip',destination.read_bytes())
    (repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')

def check(repo):
    record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    raw=(repo/record['archive']['path']).read_bytes()
    require(row(record['archive']['path'],raw)==record['archive'],'Detection proof archive digest differs')
    files=unpack(raw);transition(repo,record,files)
    count=0
    def reject(change):
        nonlocal count
        candidate,proof=copy.deepcopy(record),dict(files)
        change(candidate,proof)
        # Refresh the outer inventory so semantic fixtures reach the inner checks.
        candidate['files']=[row(n,b) for n,b in sorted(proof.items())]
        try:validate_measurement(candidate,proof,repo)
        except (ValueError,KeyError,TypeError,ET.ParseError):count+=1;return
        raise ValueError('Detection semantic negative fixture accepted')
    for key in LIMITS:reject(lambda r,f,k=key:r['limits'].__setitem__(k,True))
    reject(lambda r,f:r['coverage'].__setitem__('fullConsumers',0))
    reject(lambda r,f:r['managedPackage'].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['nativePackages'][0].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['candidateSpdx'].__setitem__('sha256','0'*64))
    for name in [PRODUCT[0],PRODUCT[2],OWN[0]]:
        prefix='source/' if name in PRODUCT else 'review-tools/'
        reject(lambda r,f,n=prefix+name:f.__setitem__(n,f[n]+b'\n// drift\n'))
    def consumer(r,f,kind):
        values=json.loads(f['consumers/execution.json']);e=values[0];out=e['outputs']
        if kind=='runtime':out['runtimeVersion']='99.0.0'
        elif kind=='api':out['apiSha256']='0'*64
        elif kind=='scores':out['detectionChecks']=0
        elif kind=='failure':out['rejectedBatches']=0
        elif kind=='shape':out['shapeRejections']=0
        elif kind=='nms':out['nmsPolicies']=0
        elif kind=='coordinates':out['originalImageCoordinates']=False
        elif kind=='native':out['native'][0]['sha256']='0'*64
        elif kind=='path':out['native'][0]['path']='C:/outside.dll'
        elif kind=='assembly':out['consumerAssemblyName']='OpenCvSharp.Tests'
        elif kind=='cache':e['cachedArchives'][0]['sha256']='0'*64
        else:e['consumerExitCode']=1
        f['consumers/windows-full-netcoreapp3.1/stdout.json']=json.dumps(out).encode()
        f['consumers/execution.json']=json.dumps(values).encode()
    for kind in ['runtime','api','scores','failure','shape','nms','coordinates','native','path','assembly','cache','exit']:
        reject(lambda r,f,k=kind:consumer(r,f,k))
    def unit(r,f):
        values=json.loads(f['tests/execution.json']);values[0]['nativeSmokeEnabled']=False
        f['tests/execution.json']=json.dumps(values).encode()
    reject(unit)
    print('DETECTION_51_EVIDENCE_OK consumers=18 package_tests=8 detection_tests=27 dnn_tests=90 native_files=225 negative_fixtures='+str(count)+' native_rebuilt=false stable_promoted=false')

if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root',type=Path,required=True)
    parser.add_argument('--collect',type=Path)
    args=parser.parse_args();repo=args.repository_root.resolve()
    if args.collect:collect(repo,args.collect.resolve())
    check(repo)
