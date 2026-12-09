"""Retain actual JP2 ICC admission regressions and same-package consumers."""
import argparse,copy,hashlib,io,json,re,subprocess,zipfile
from pathlib import Path
from xml.etree import ElementTree as E
from ManagedPreflight51History import BASE,MANAGED,TOOLS,canonical,sha,transition,git

PREFIX='packaging/codec/jp2-icc-5.1.0'
IMPLEMENTATION='3e4538265372f0f5053e43e6d2c024bf49d32c89'
SCOPES=['Directory.Build.props','src/OpenCvSharp','tests/OpenCvSharp.Tests']
OWN=['scripts/Jp2Icc51Evidence.py','scripts/Test-Jp2Icc51Evidence.ps1','scripts/ManagedPreflight51History.py',
 'scripts/ManagedPreflight51History.Common.ps1','scripts/AvifIcc51History.Common.ps1',
 'scripts/Test-ModernApi51Evidence.ps1','scripts/Test-LocalPackageSbom51Evidence.ps1',
 'scripts/Test-ImagePreflightMutationCorpus.ps1','scripts/fixtures/jp2-icc51-consumer/Consumer.csproj',
 'scripts/fixtures/jp2-icc51-consumer/Program.cs','scripts/Test-TypedMatOwnerLifetimeMatrix.ps1',
 'scripts/Test-Performance51Evidence.ps1','packaging/performance/perf-001-avif-icc-5.1.0-before.json',
 'packaging/performance/perf-001-avif-icc-5.1.0-after.json',PREFIX+'-evolution.json',PREFIX+'-evidence.schema.json']+TOOLS
OWN=list(dict.fromkeys(OWN))
LIMITS=dict.fromkeys(['nativeRebuilt','historicalPackagesRebuilt','completeMetadataValidated','iccContentsValidated',
 'nativeAllocationBoundProven','allColourConversionValidated','rawJ2kIccValidated','completeCurrentInvariantSuiteClaimed',
 'finalSbomApproved','publicationAllowed'],False)

def require(ok,message):
 if not ok:raise ValueError(message)
def row(path,raw):return dict(path=path,bytes=len(raw),sha256=sha(raw))
def snapshot(files):
 rows=[row(n,canonical(b)) for n,b in sorted(files.items())]
 return dict(paths=SCOPES,fileCount=len(rows),sha256=sha(''.join(r['path']+'|'+str(r['bytes'])+'|'+r['sha256']+'\n' for r in rows).encode()))
def archived(repo,commit,scopes):
 with zipfile.ZipFile(io.BytesIO(git(repo,'archive','--format=zip',commit,'--',*scopes))) as z:return {n:z.read(n) for n in z.namelist() if not n.endswith('/')}
def current(repo,history=None):
 names=git(repo,'ls-files','--cached','--others','--exclude-standard','--',*SCOPES).decode().splitlines()
 require(len(names)==len(set(names)),'Unique managed source inputs required')
 values={n:measured(repo,n,history) for n in names}
 return snapshot({n:b for n,b in values.items() if b is not None})

def measured(repo,path,history=None):
 raw=(repo/path).read_bytes()
 if history is not None and getattr(history,'tiff',None) is not None:
  from TiffIcc51History import previous
  return previous(repo,path,raw,history.tiff)
 return raw
def unpack(raw):
 with zipfile.ZipFile(io.BytesIO(raw)) as z:
  require(z.testzip() is None and len(z.namelist())==len(set(z.namelist())),'ZIP CRC or duplicate entries differ')
  require(all(not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)',n) for n in z.namelist()),'Unsafe evidence entry')
  return {n:z.read(n) for n in z.namelist() if not n.endswith('/')}
def trx(raw):
 root=E.fromstring(raw);ns={'t':'http://microsoft.com/schemas/VisualStudio/TeamTest/2010'}
 counts=root.find('.//t:Counters',ns);results=root.findall('.//t:UnitTestResult',ns)
 require(counts is not None,'Actual TRX counters required')
 values={n:int(counts.attrib.get(n,0)) for n in ['total','executed','passed','failed','notExecuted']}
 require(len(results)==values['total'] and len({x.attrib['testName'] for x in results})==len(results),'Actual named test inventory required')
 require(sum(x.attrib['outcome']=='Passed' for x in results)==values['passed'] and sum(x.attrib['outcome']=='Failed' for x in results)==values['failed'],'TRX outcome totals differ')
 return values,{x.attrib['testName']:x.attrib['outcome'] for x in results}

def validate(record,files,repo):
 require(record['schemaVersion']==1 and record['status']=='verified-jp2-stored-icc-managed-admission' and record['implementationCommit']==IMPLEMENTATION
  and record['baselineCommit']==BASE and record['limits']==LIMITS,'JP2 managed scope/limits differ')
 history=transition(repo)
 require(record['generatorInputs']==[row(n,canonical(measured(repo,n,history))) for n in OWN],'JP2 executed evidence tooling differs')
 require(record['managedSourceSet']==current(repo,history)==snapshot(archived(repo,IMPLEMENTATION,SCOPES)),'Current managed source differs from measured implementation')
 require(record['files']==[row(n,b) for n,b in sorted(files.items())],'Retained proof inventory differs')
 for name in MANAGED:require(files['source/'+name]==canonical(measured(repo,name,history)),'Actual JP2 source bytes differ')
 for name in MANAGED[:-1]:require(files['before/'+name]==canonical(git(repo,'show',BASE+':'+name)),'Actual pre-fix parser differs')
 before,names=trx(files['tests/before.trx'])
 require(before==dict(total=37,executed=37,passed=19,failed=18,notExecuted=0),'Old JP2 regression cohort differs')
 require(all('Jp2IccPreflightTests.' in n for n in names),'Only exact JP2 cases allowed')
 for tfm in ['net8.0','net10.0']:
  counts,results=trx(files['tests/'+tfm+'.trx'])
  require(counts==dict(total=37,executed=37,passed=37,failed=0,notExecuted=0) and results.keys()==names.keys(),'Fixed JP2 cohort differs')
  counts,results=trx(files['tests/'+tfm+'-preflight.trx'])
  require(counts==dict(total=975,executed=975,passed=975,failed=0,notExecuted=0),'Full preflight regression cohort differs')
  require(sum('Jp2IccPreflightTests.' in n for n in results)==37,'JP2 cases missing from full preflight')
 reference=json.loads(files['reference/source.json'])
 require(reference==dict(url='https://raw.githubusercontent.com/uclouvain/openjpeg/v2.5.4/src/lib/openjp2/jp2.c',bytes=len(files['reference/openjpeg-2.5.4-jp2.c']),sha256=sha(files['reference/openjpeg-2.5.4-jp2.c'])),'Pinned OpenJPEG reference differs')
 require(sha(files['fixtures/with-icc.jp2'])=='01e57e2194559bdd923a4de6bf9cf93a28deadb04fb5c58f5c836903b917dc99'
  and sha(files['fixtures/without-icc.jp2'])=='28d8ff63c97109362c5819f707441a03c13908d2668c64d0bc0999a083418381'
  and len(files['fixtures/profile.icc'])==588 and sha(files['fixtures/pixels.rgb'])=='ed4854d2929b3c27b2e988aa6ed26f75d80bcf449cb987331c8a1b2e270ebfc4','Actual independently decoded fixtures differ')
 audit=json.loads(files['fixtures/audit.json'])
 require(audit['generator']=='Pillow 13.0.0' and audit['openjpeg']=='2.5.4' and audit['width']==4 and audit['height']==3 and audit['pixelsSha256']==sha(files['fixtures/pixels.rgb']),'Independent fixture decode audit differs')
 package=files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg'];contents=unpack(package)
 require(record['managedPackage']==row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package),'Actual new managed package differs')
 assemblies={n:b for n,b in contents.items() if n.startswith('lib/') and n.endswith('.dll')}
 require(len(assemblies)==15 and len({n.split('/')[1] for n in assemblies})==15,'All fifteen managed TFMs required')
 nuspec=E.fromstring(contents['JYPPX.OpenCV.CSharp.API.nuspec']);ns={'n':nuspec.tag.split('}')[0][1:]}
 metadata=nuspec.find('n:metadata',ns)
 require(metadata.find('n:version',ns).text=='5.1.0' and metadata.find('n:repository',ns).attrib['commit']==IMPLEMENTATION,'New package source/version metadata differs')
 hosted=json.loads((repo/'packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json').read_bytes())
 require(record['nativeReference']==row('packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json',(repo/'packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json').read_bytes()),'Original hosted native reference differs')
 runs=json.loads(files['consumers/execution.json'])
 require([(r['profile'],r['framework']) for r in runs]==[(p,t) for p in ['full','mini'] for t in ['net8.0','net10.0']],'Four exact actual package consumers required')
 for run in runs:
  profile,tfm=run['profile'],run['framework'];prefix='consumers/'+profile+'-'+tfm+'/'
  result=json.loads(files[prefix+'stdout.json'])
  require(run['buildExitCode']==run['consumerExitCode']==0 and result==run['outputs'] and result['status']=='passed'
   and result['iccBytes']==588 and result['preNativeRejections']==3 and result['apiSha256']==sha(assemblies['lib/'+tfm+'/JYPPX.OpenCV.CSharp.API.dll']),'Actual package output/assembly differs')
  require(len(result['decoded'])==2 and all(x['pixelSha256']=='e87f0a66f94a55b38a933cf0d357bc08a4b565a9d5ee5dc0a42552db8fa08256' and x['rows']==3 and x['columns']==4 for x in result['decoded']),'Actual JP2 decoded samples differ')
  native=next(v for v in hosted['variants'] if v['profile']==profile)
  runtime=next(p for p in native['packages'] if '.runtime.' in p['fileName'])
  expected={n['path'].rsplit('/',1)[-1]:n['sha256'] for n in runtime['entries'] if n['path'].endswith('.dll')}
  require(len(result['native'])>=3 and all(x['sha256']==expected[x['path'].replace('\\','/').rsplit('/',1)[-1]] for x in result['native']),'Actually loaded native module bytes differ from hosted package')
  stderr=files[prefix+'stderr.log'].decode('utf-8-sig').strip()
  require(stderr=='' or ('Image has unknown or unspecified color space, SRGB is assumed' in stderr and stderr.count('\n')==0),'Unexpected consumer diagnostic')
  cached=json.loads(files[prefix+'cache-archives.json'])
  require(sorted(x['sha256'] for x in cached)==sorted([sha(package),runtime['sha256']]),'Isolated package cache differs')
 require(len(record['historicalReferences'])==4,'Original AVIF/lifetime/modern/SBOM receipt references required')
 for ref in record['historicalReferences']:require(ref==row(ref['path'],canonical((repo/ref['path']).read_bytes())),'Historical receipt logical bytes changed')

def collect(repo,root):
 require(not (repo/(PREFIX+'-evidence.json')).exists(),'Preserve prior proof collection')
 files={}
 mapping={'tests/before.trx':'before-final-results/jp2.trx','tests/net8.0.trx':'after-final-results2/jp2.trx',
 'tests/net10.0.trx':'after-net10/jp2.trx','build/15-tfm.log':'build-15tfm.log','consumers/execution.json':'package-consumers.json'}
 for n,p in mapping.items():files[n]=(root/p).read_bytes()
 for group in ['fixtures','reference']:
  for p in sorted((root/group).iterdir()):
   if p.is_file() and p.name!='base64.json':files[group+'/'+p.name]=p.read_bytes()
 for name in MANAGED:files['source/'+name]=canonical((repo/name).read_bytes())
 for name in MANAGED[:-1]:files['before/'+name]=canonical(git(repo,'show',BASE+':'+name))
 log=(root/'all-preflight-retry.log').read_text(encoding='utf-8-sig')
 for tfm,path in re.findall(r'IMAGE_PREFLIGHT_MUTATION_FRAMEWORK_OK framework=(net[^ ]+) tests_passed=975 timeout_seconds=180 trx=([^\r\n]+)',log):files['tests/'+tfm+'-preflight.trx']=Path(path).read_bytes()
 package=(root/'packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg').read_bytes();files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg']=package
 for profile in ['full','mini']:
  for tfm in ['net8.0','net10.0']:
   name=profile+'-'+tfm;prefix='consumers/'+name+'/'
   for suffix in ['stdout.json','stderr.log']:files[prefix+suffix]=(root/('consumer-v2-'+name+'.'+suffix)).read_bytes()
   files[prefix+'build.log']=(root/('consumer-build-v2-'+name+'.log')).read_bytes()
   cache=[]
   for p in sorted((root/'consumer-nuget-v2'/name).rglob('*.nupkg')):cache.append(row(p.name,p.read_bytes()))
   files[prefix+'cache-archives.json']=(json.dumps(cache,indent=2)+'\n').encode()
 refs=['packaging/codec/avif-icc-5.1.0-evidence.json','packaging/performance/typed-mat-package-lifetime-5.1.0.json',
 'packaging/runtime/modern-api-5.1.0-evidence.json','packaging/release/opencv-5.1.0-local-sbom-evidence.json']
 native='packaging/release/opencv-5.1.0-hosted-libpng-x64-evidence.json'
 record=dict(schemaVersion=1,status='verified-jp2-stored-icc-managed-admission',implementationCommit=IMPLEMENTATION,baselineCommit=BASE,
  managedSourceSet=current(repo),managedPackage=row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package),
  nativeReference=row(native,(repo/native).read_bytes()),historicalReferences=[row(n,canonical((repo/n).read_bytes())) for n in refs],
  generatorInputs=[row(n,canonical((repo/n).read_bytes())) for n in OWN],files=[row(n,b) for n,b in sorted(files.items())],limits=LIMITS)
 validate(record,files,repo)
 path=repo/PREFIX/'evidence.zip';path.parent.mkdir(exist_ok=True)
 with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
  for n,b in sorted(files.items()):
   item=zipfile.ZipInfo(n,(2000,1,1,0,0,0));item.compress_type=zipfile.ZIP_DEFLATED;z.writestr(item,b)
 record['archive']=row(PREFIX+'/evidence.zip',path.read_bytes());(repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8',newline='\n')

def verify(repo):
 record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes());raw=(repo/record['archive']['path']).read_bytes()
 require(record['archive']==row(PREFIX+'/evidence.zip',raw),'Actual proof archive changed')
 files=unpack(raw);validate(record,files,repo);count=0
 def reject(edit):
  nonlocal count
  r=copy.deepcopy(record);f=dict(files);edit(r,f);r['files']=[row(n,b) for n,b in sorted(f.items())]
  try:validate(r,f,repo)
  except (ValueError,KeyError,E.ParseError):count+=1;return
  raise ValueError('JP2 semantic tampering fixture accepted')
 for key in LIMITS:reject(lambda r,f,k=key:r['limits'].__setitem__(k,True))
 for key in ['implementationCommit','baselineCommit']:reject(lambda r,f,k=key:r.__setitem__(k,'0'*40))
 for name in ['tests/before.trx','tests/net8.0.trx','tests/net10.0-preflight.trx']:
  reject(lambda r,f,n=name:f.__setitem__(n,f[n].replace(b'outcome="Passed"',b'outcome="Failed"',1)))
 reject(lambda r,f:f.__setitem__('fixtures/profile.icc',b'forged'))
 reject(lambda r,f:f.__setitem__('consumers/full-net8.0/stdout.json',b'{}'))
 print('JP2_ICC_51_EVIDENCE_OK before_failed=18 jp2_per_tfm=37 preflight_per_tfm=975 tfms=15 consumers=4 negative_fixtures='+str(count)+' native_rebuilt=false publication=false',flush=True)

if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,required=True);p.add_argument('--collect-root',type=Path);a=p.parse_args()
 repo=a.repository_root.resolve()
 if a.collect_root:collect(repo,a.collect_root.resolve())
 verify(repo)
