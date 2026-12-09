"""Verify actual TIFF ICC regressions, fifteen-TFM packaging, and native consumers."""
import argparse
import copy
import io
import json
from pathlib import Path
import re
import zipfile
from xml.etree import ElementTree as E
from TiffIcc51History import (BASE,IMPLEMENTATION,PREFIX,MANAGED,OWN,LIMITS,
                              canonical,sha,row,git,snapshot,current_sources,transition,prior_async)

BASELINE_ASSEMBLY_SHA256='aeb1e69a3fb0ba74bd80674a11e0a50c35dc3c549aabfa990e0b14962fbde350'
PIXEL8='8cdb5cc80064f314ad94d67b318eb1a726ff4e4515c449a1c7323f7e02fec971'
PIXEL16='f801577e8f026848822e0b355d48028500cf8f0a67b5bc7226cf74b5f65f6bc1'
FIXTURES={
 'classic-le-without-icc.tif':'26cbde5504865a28acaf2b07cd96c2235215b4d96b6fc7af28ed3374af2ee941',
 'classic-le-with-icc.tif':'9f2edfee05fff08c198426298808ab9a9dfa8221de7949873250ac3998abdaa6',
 'classic-be-without-icc.tif':'ba04d87afdef18cc5da684ee2b5dbcf548ebdc2dd6a6c73a34b7a72ed1f02db6',
 'classic-be-with-icc.tif':'092f4c901ddf4904467fa7c4d8d3ae6fe542b9fa80909b7dc0b5175d080e0747',
 'big-le-without-icc.tif':'e9dce7439d6fc4d12b73ad205ef64c2dcccf17d13dcafaea6275a9eb0b11a326',
 'big-le-with-icc.tif':'9b0d0ff66f14f5ff4122aaa2d34ef36c5d119ad9becad4d79b975117e928097f',
 'big-be-without-icc.tif':'009961b6c07fbe66bf58964078656ca52a56aa831bae66916cc7efbc96e44dc2',
 'big-be-with-icc.tif':'58a9459769e6d9a624821b7d37627b52abc5b98859cf9ded28569bbbceb05ce0'}
NATIVE='packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json'
REFS=['packaging/codec/jp2-icc-5.1.0-evidence.json','packaging/codec/avif-icc-5.1.0-evidence.json',
      'packaging/performance/typed-mat-package-lifetime-5.1.0.json','packaging/runtime/modern-api-5.1.0-evidence.json']

def require(ok,message):
    if not ok:raise ValueError(message)
def unpack(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        names=archive.namelist()
        require(archive.testzip() is None and len(names)==len(set(names)),'ZIP CRC or duplicate names differ')
        require(all(not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)',n) for n in names),'Unsafe archive path')
        return {n:archive.read(n) for n in names if not n.endswith('/')}
def trx(raw):
    root=E.fromstring(raw);ns={'t':'http://microsoft.com/schemas/VisualStudio/TeamTest/2010'}
    counts=root.find('.//t:Counters',ns);results=root.findall('.//t:UnitTestResult',ns)
    require(counts is not None,'Actual TRX counters required')
    values={n:int(counts.attrib.get(n,0)) for n in ['total','executed','passed','failed','notExecuted']}
    names={r.attrib['testName']:r.attrib['outcome'] for r in results}
    require(len(results)==len(names)==values['total'],'Unique named TRX inventory required')
    require(sum(v=='Passed' for v in names.values())==values['passed'] and
            sum(v=='Failed' for v in names.values())==values['failed'],'TRX outcomes differ from counters')
    return values,names

def validate(record,files,repo):
    require(record['schemaVersion']==1 and record['status']=='verified-tiff-stored-icc-managed-admission' and
            record['implementationCommit']==IMPLEMENTATION and record['baselineCommit']==BASE and
            record['limits']==LIMITS,'TIFF source, status, or release boundary differs')
    history=transition(repo,record)
    require(record['files']==[row(n,b) for n,b in sorted(files.items())],'Retained TIFF proof inventory differs')
    for name in MANAGED:
        require(files['source/'+name]==canonical((repo/name).read_bytes()),'Measured TIFF source differs: '+name)
    for name in MANAGED[:-1]:
        require(files['before/'+name]==canonical(git(repo,'show',BASE+':'+name)),'Actual pre-fix TIFF source differs')
    for name in OWN:
        require(files['review-tools/'+name]==canonical(prior_async(repo,name,(repo/name).read_bytes(),history.async_video)),
                'Retained review tool differs')
    require(sha(files['control/baseline-api.dll'])==BASELINE_ASSEMBLY_SHA256,'Actual baseline assembly differs')
    before,names=trx(files['tests/before.trx'])
    require(before==dict(total=30,executed=30,passed=13,failed=17,notExecuted=0) and
            all('TiffIccPreflightTests.' in name for name in names),'Actual old TIFF regression cohort differs')
    for framework in ['net8.0','net10.0']:
        counts,actual=trx(files['tests/'+framework+'.trx'])
        require(counts==dict(total=30,executed=30,passed=30,failed=0,notExecuted=0) and actual.keys()==names.keys(),
                'Fixed TIFF focused cohort differs')
        counts,actual=trx(files['tests/'+framework+'-preflight.trx'])
        require(counts==dict(total=1066,executed=1066,passed=1066,failed=0,notExecuted=0) and
                all('Preflight' in name for name in actual),'Actual preflight regression differs')
    require(b'MANAGED_API_BASELINE_OK' in files['build/api-baseline.log'] and
            b'types=647 members=7010 namespaces=41' in files['build/api-baseline.log'],'Public API compatibility check missing')
    package=files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg'];contents=unpack(package)
    require(record['managedPackage']==row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package),'Measured managed package differs')
    assemblies={n:b for n,b in contents.items() if n.startswith('lib/') and n.endswith('.dll')}
    require(len(assemblies)==15 and len({n.split('/')[1] for n in assemblies})==15,'Fifteen target frameworks required')
    spec=E.fromstring(contents['JYPPX.OpenCV.CSharp.API.nuspec']);ns={'n':spec.tag.split('}')[0][1:]}
    metadata=spec.find('n:metadata',ns)
    require(metadata.find('n:version',ns).text=='5.1.0' and metadata.find('n:repository',ns).attrib['commit']==IMPLEMENTATION,
            'Managed package version or actual build commit differs')
    fixture_audit=json.loads(files['fixtures/audit.json'])
    require(fixture_audit['independentDecoder']=='tifffile 2026.11.16' and
            fixture_audit['secondaryDecoder']=='Pillow 13.0.0' and len(fixture_audit['fixtures'])==8,
            'Independent decoder identity or fixture count differs')
    secondary=fixture_audit['secondaryDecoderResults']
    require(len(secondary)==4 and sum(r.get('pageDecodes',0) for r in secondary)==12 and
            next(r for r in secondary if r['fixture']=='big-be')['status']=='original-fixture-not-supported',
            'Pillow BigTIFF limitation must remain explicit')
    require(len(files['fixtures/profile.icc'])==588 and
            sha(files['fixtures/profile.icc'])=='ae5d6343dea7fd334b851c71cc34b8e6c7056c04dc550246fadd2a683b625754',
            'Actual independently read stored profile differs')
    require([r['file'] for r in fixture_audit['fixtures']]==list(FIXTURES),'Exact fixture order required')
    for name,digest in FIXTURES.items():
        require(sha(files['fixtures/'+name])==digest,'Measured TIFF image differs: '+name)
    for fixture in fixture_audit['fixtures']:
        expected=PIXEL16 if '-be-' in fixture['file'] else PIXEL8
        require(sha(files['fixtures/'+fixture['expectedBgr']])==fixture['pixelSha256']==expected and
                fixture['width']==4 and fixture['height']==3 and fixture['pages']==2 and fixture['channels']==3,
                'Independent full-precision TIFF pixels differ')
    native_raw=(repo/NATIVE).read_bytes()
    require(native_raw==git(repo,'show',BASE+':'+NATIVE) and record['nativeReference']==row(NATIVE,native_raw),
            'Original native reference changed')
    native=json.loads(native_raw)
    require(record['historicalReferences']==[row(n,canonical((repo/n).read_bytes())) for n in REFS],
            'Historical receipt reference differs')
    for name in REFS:
        require(canonical((repo/name).read_bytes())==canonical(git(repo,'show',BASE+':'+name)),'Historical receipt was rewritten')
    runs=json.loads(files['consumers/execution.json'])
    require([(r['profile'],r['framework']) for r in runs]==[(p,t) for p in ['full','mini'] for t in ['net8.0','net10.0']],
            'Four exact package consumers required')
    for run in runs:
        profile,framework=run['profile'],run['framework'];prefix='consumers/'+profile+'-'+framework+'/'
        result=json.loads(files[prefix+'stdout.json'])
        require(run['buildExitCode']==run['consumerExitCode']==0 and result==run['outputs'] and result['status']=='passed' and
                result['preNativeRejections']==16 and len(result['decoded'])==8 and
                result['apiSha256']==sha(assemblies['lib/'+framework+'/JYPPX.OpenCV.CSharp.API.dll']),
                'Actual package consumer output or managed assembly differs')
        require([v['fixture'] for v in result['decoded']]==list(FIXTURES),'Actual decode matrix differs')
        for decoded in result['decoded']:
            name=decoded['fixture'];depth=16 if '-be-' in name else 8
            require(decoded['encodedSha256']==FIXTURES[name] and decoded['pixelSha256']==(PIXEL16 if depth==16 else PIXEL8) and
                    decoded['bitDepth']==depth and decoded['rows']==3 and decoded['columns']==4 and
                    decoded['iccBytes']==(0 if '-without-icc.' in name else 1176),'Actual TIFF pixel/storage result differs')
        variant=next(v for v in native['variants'] if v['profile']==profile)
        runtime=next(p for p in variant['packages'] if '.runtime.' in p['fileName'])
        dlls={r['path'].rsplit('/',1)[-1]:r['sha256'] for r in runtime['entries'] if r['path'].endswith('.dll')}
        application=run['command'][1].replace('\\','/').rsplit('/',1)[0]+'/runtimes/win-x64/native'
        require(len(result['native'])>=3 and all(m['path'].replace('\\','/').rsplit('/',1)[0].casefold()==application.casefold() and
                m['sha256']==dlls[m['path'].replace('\\','/').rsplit('/',1)[-1]] for m in result['native']),
                'Actual loaded DLL path or original native bytes differ')
        require(sorted(r['sha256'] for r in run['cachedArchives'])==sorted([sha(package),runtime['sha256']]),
                'Isolated restore cache did not use the exact measured packages')
        require(files[prefix+'stderr.log'].strip()==b'','Unexpected native TIFF diagnostic')

def collect(repo,root):
    require(not (repo/(PREFIX+'-evidence.json')).exists(),'Preserve prior TIFF evidence')
    files={}
    mapping={'tests/before.trx':'before-frozen-results/before.trx','tests/net8.0.trx':'after-net8.0/tiff-icc.trx',
             'tests/net10.0.trx':'after-net10.0/tiff-icc.trx','tests/net8.0-preflight.trx':'after-net8.0/preflight.trx',
             'tests/net10.0-preflight.trx':'after-net10.0/preflight.trx','build/15-tfm.log':'build-15tfm.log',
             'build/api-baseline.log':'api-baseline.log','control/baseline-api.dll':'before-build/bin/OpenCvSharp/release_net8.0/JYPPX.OpenCV.CSharp.API.dll',
             'control/Before.csproj':'before-frozen/Before.csproj','control/before.log':'before-frozen-v2.log',
             'consumers/execution.json':'package-consumers.json','fixtures/generate.py':'make-fixtures.py',
             'fixtures/generation.log':'fixture-generation.log','fixtures/tifffile-tool-install.log':'tifffile-tool-install.log'}
    for name,path in mapping.items():files[name]=(root/path).read_bytes()
    for path in sorted((root/'fixtures').iterdir()):
        if path.is_file():files['fixtures/'+path.name]=path.read_bytes()
    for name in MANAGED:files['source/'+name]=canonical((repo/name).read_bytes())
    for name in MANAGED[:-1]:files['before/'+name]=canonical(git(repo,'show',BASE+':'+name))
    for name in OWN:files['review-tools/'+name]=canonical((repo/name).read_bytes())
    for profile in ['full','mini']:
        for framework in ['net8.0','net10.0']:
            name=profile+'-'+framework;prefix='consumers/'+name+'/'
            for target,source in [('stdout.json','consumer-'+name+'.stdout.json'),('stderr.log','consumer-'+name+'.stderr.log'),
                                  ('build.log','consumer-build-'+name+'.log')]:files[prefix+target]=(root/source).read_bytes()
    package=(root/'packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg').read_bytes()
    files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg']=package
    record=dict(schemaVersion=1,status='verified-tiff-stored-icc-managed-admission',implementationCommit=IMPLEMENTATION,
                baselineCommit=BASE,managedSourceSet=snapshot(current_sources(repo)),
                managedPackage=row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package),
                nativeReference=row(NATIVE,(repo/NATIVE).read_bytes()),historicalReferences=[row(n,canonical((repo/n).read_bytes())) for n in REFS],
                generatorInputs=[row(n,canonical((repo/n).read_bytes())) for n in OWN],files=[row(n,b) for n,b in sorted(files.items())],limits=LIMITS)
    validate(record,files,repo)
    path=repo/PREFIX/'evidence.zip';path.parent.mkdir(exist_ok=True)
    with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as archive:
        for name,raw in sorted(files.items()):
            entry=zipfile.ZipInfo(name,(2000,1,1,0,0,0));entry.compress_type=zipfile.ZIP_DEFLATED;archive.writestr(entry,raw)
    record['archive']=row(PREFIX+'/evidence.zip',path.read_bytes())
    (repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8',newline='\n')

def verify(repo):
    record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes());raw=(repo/record['archive']['path']).read_bytes()
    require(record['archive']==row(PREFIX+'/evidence.zip',raw),'Actual TIFF evidence archive differs')
    files=unpack(raw);validate(record,files,repo);count=0
    def reject(edit):
        nonlocal count
        r=copy.deepcopy(record);f=dict(files);edit(r,f);r['files']=[row(n,b) for n,b in sorted(f.items())]
        try:validate(r,f,repo)
        except (ValueError,KeyError,E.ParseError):count+=1;return
        raise ValueError('TIFF evidence semantic mutation was accepted')
    for key in LIMITS:reject(lambda r,f,k=key:r['limits'].__setitem__(k,True))
    for key in ['implementationCommit','baselineCommit']:reject(lambda r,f,k=key:r.__setitem__(k,'0'*40))
    for key in ['managedSourceSet','managedPackage','nativeReference']:reject(lambda r,f,k=key:r[k].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['generatorInputs'][0].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['historicalReferences'][0].__setitem__('sha256','0'*64))
    for name in MANAGED:reject(lambda r,f,n=name:f.__setitem__('source/'+n,f['source/'+n]+b'\n//changed\n'))
    for name in ['before','net8.0','net10.0','net8.0-preflight','net10.0-preflight']:
        reject(lambda r,f,n=name:f.__setitem__('tests/'+n+'.trx',f['tests/'+n+'.trx'].replace(b'outcome="Passed"',b'outcome="Failed"',1)))
    reject(lambda r,f:f.__setitem__('control/baseline-api.dll',b'forged'))
    reject(lambda r,f:f.__setitem__('fixtures/profile.icc',b'forged'))
    reject(lambda r,f:f.__setitem__('fixtures/big-be-with-icc.tif',b'forged'))
    reject(lambda r,f:f.__setitem__('consumers/full-net8.0/stdout.json',b'{}'))
    print('TIFF_ICC_51_EVIDENCE_OK before_failed=17 focused_per_tfm=30 preflight_per_tfm=1066 tfms=15 consumers=4 decoded=32 pre_native_rejections=64 negative_fixtures='+str(count)+' native_rebuilt=false publication=false',flush=True)

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,required=True);p.add_argument('--collect-root',type=Path)
    args=p.parse_args();repo=args.repository_root.resolve()
    if args.collect_root:collect(repo,args.collect_root.resolve())
    verify(repo)
