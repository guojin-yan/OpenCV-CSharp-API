"""Validate exact tool sources, original package identities and diagnostic execution semantics."""
import argparse,copy,hashlib,io,json,subprocess,zipfile
from pathlib import Path,PurePosixPath

BASE='0d5186409162ec0c126f474a98024dbe150a3348'
IMPLEMENTATION='5bad78a1b6e8cbe678ca14e1f9004d79a0d8c8b0'
MEASUREMENT='e49db55adfba0e380181dfa447e6c510719b089b'
PREFIX='packaging/dnn/diagnostics-5.1.0'
SCOPES=['tools/DnnDiagnosticsProbe','Directory.Build.props','global.json']
OWN=['scripts/DnnDiagnostics51Evidence.py','scripts/Test-DnnDiagnostics51Evidence.ps1',
 'scripts/Measure-DnnDiagnostics51Consumers.py','scripts/Test-DnnDiagnosticsContract.ps1',PREFIX+'-evidence.schema.json',
 'packaging/dnn/runtime-dnn-diagnostics-contract.json','packaging/dnn/runtime-dnn-diagnostics-contract.schema.json',
 'docs/articles/dnn-quantization-backend-diagnostics-adr.md','compatibility/opencv-5.1.0/dnn-diagnostics-internal.json']
REFERENCES=['packaging/dnn/detection-5.1.0-evidence.json','packaging/dnn/detection-5.1.0/evidence.zip']
LIMITS=dict.fromkeys(['corePublicApiChanged','nativeRebuilt','newPackageIdentity','stableApiPromoted',
 'effectiveBackendTargetVerified','allModernFrameworksValidated','allOnnxSchemasInspected','nativeAllocationBoundProven',
 'arbitraryModelAccuracyProven','producerIsolationClaimed','completeCurrentInvariantSuiteClaimed','publicationAllowed'],False)
COVERAGE=dict(consumers=8,fixtures=23,managedChecksPerConsumer=119,truncatedPrefixRejectionsPerConsumer=300,
 admissionRejectionsPerConsumer=20,verifiedProbeExecutions=76,coreRecoveries=20,loadedNativeFiles=100,cachedArchives=16)
sha=lambda b:hashlib.sha256(b).hexdigest()
canonical=lambda b:(b.decode('utf-8-sig').replace('\r\n','\n').replace('\r','\n').rstrip()+'\n').encode()
row=lambda n,b:dict(path=n,bytes=len(b),sha256=sha(b))
def need(ok,reason):
 if not ok:raise ValueError(reason)
def git(repo,*args):return subprocess.check_output(['git','-C',str(repo),*args])
def archived(repo,commit,paths):
 with zipfile.ZipFile(io.BytesIO(git(repo,'archive','--format=zip',commit,'--',*paths))) as z:
  return {n:z.read(n) for n in z.namelist() if not n.endswith('/')}
def snapshot(files):
 rows=[row(n,canonical(b)) for n,b in sorted(files.items())]
 return dict(fileCount=len(rows),sha256=sha(''.join(x['path']+'|'+str(x['bytes'])+'|'+x['sha256']+'\n' for x in rows).encode()),inputs=rows)
def source_files(repo):
 names=git(repo,'ls-files','--cached','--others','--exclude-standard','--',*SCOPES).decode().splitlines()
 need(len(names)==len(set(names)),'duplicate tool input');return {n:(repo/n).read_bytes() for n in names}
def context(repo):
 originals=archived(repo,BASE,REFERENCES)
 for n,b in originals.items():need((repo/n).read_bytes()==b if n.endswith('.zip') else canonical((repo/n).read_bytes())==canonical(b),'original detection reference changed')
 old=json.loads(originals[REFERENCES[0]]);need(sha(originals[REFERENCES[1]])==old['archive']['sha256'],'original proof digest')
 with zipfile.ZipFile(io.BytesIO(originals[REFERENCES[1]])) as z:
  native=json.loads(z.read('audit/live-inputs.json'))['loadedNativeFiles']
  api={tfm:sha(z.read('assemblies/'+tfm+'/JYPPX.OpenCV.CSharp.API.dll')) for tfm in ['net8.0','net10.0']}
 allow={}
 for item in native:
  key=(item['platform'],item['profile'],PurePosixPath(item['path'].replace('\\','/')).name)
  value=(item['sha256'],item['bytes']);need(key not in allow or allow[key]==value,'conflicting old native input');allow[key]=value
 packages=[dict(old['managedPackage'],path='feed/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg')]+old['nativePackages']
 return dict(originals=originals,old=old,allow=allow,api=api,packages=packages)
def validate_sources(repo,record,ctx):
 need(record['schemaVersion']==1 and type(record['schemaVersion']) is int and record['status']=='verified-internal-dnn-diagnostics-prototype','diagnostic identity')
 need(record['baselineCommit']==BASE and record['implementationCommit']==IMPLEMENTATION and record['measurementSourceCommit']==MEASUREMENT,'diagnostic source commits')
 for commit in [BASE,IMPLEMENTATION,MEASUREMENT]:need(subprocess.run(['git','-C',str(repo),'merge-base','--is-ancestor',commit,'HEAD'],capture_output=True).returncode==0,'diagnostic source ancestry')
 need(record['toolSourceSet']==snapshot(source_files(repo))==snapshot(archived(repo,MEASUREMENT,SCOPES)),'tool source snapshot')
 need(snapshot(archived(repo,IMPLEMENTATION,SCOPES))==record['toolSourceSet'],'tool implementation differs from measured source')
 need(record['generatorInputs']==[row(n,canonical((repo/n).read_bytes())) for n in OWN],'diagnostic verifier inputs')
 need(record['historicalReferences']==[row(n,b if n.endswith('.zip') else canonical(b)) for n,b in ctx['originals'].items()],'diagnostic historical references')
 need(record['packages']==ctx['packages'] and record['nativeSourceIdentities']==ctx['old']['nativeSource'],'original package/native identities')
def unpack(record,repo):
 a=record['archive'];relative=PurePosixPath(a['path']);need(not relative.is_absolute() and '..' not in relative.parts,'unsafe proof path')
 b=(repo/str(relative)).read_bytes();need(row(a['path'],b)==a,'diagnostic proof digest')
 with zipfile.ZipFile(io.BytesIO(b)) as z:
  names=z.namelist();need(len(names)==len(set(names)) and len(names)<150 and sum(i.file_size for i in z.infolist())<10*1024*1024,'diagnostic proof bounds')
  need(all(not PurePosixPath(n).is_absolute() and '..' not in PurePosixPath(n).parts and '\\' not in n for n in names),'unsafe proof entry')
  files={n:z.read(n) for n in names}
 need(record['files']==[row(n,b) for n,b in sorted(files.items())],'diagnostic proof manifest')
 sums=''.join(sha(b)+'  '+n+'\n' for n,b in sorted(files.items()) if n!='SHA256SUMS').encode()
 need(files['SHA256SUMS']==sums,'diagnostic proof checksums');return files
def validate_rows(record,rows,ctx,repo):
 need(set(record['limits'])==set(LIMITS) and all(type(v) is bool and not v for v in record['limits'].values()),'diagnostic promotion limits')
 need(record['coverage']==COVERAGE and all(type(v) is int for v in record['coverage'].values()),'diagnostic coverage')
 wanted=[(p,q,t) for p in ['windows','linux'] for q in ['full','mini'] for t in ['net8.0','net10.0']]
 need([(x['platform'],x['profile'],x['framework']) for x in rows]==wanted,'diagnostic consumer matrix')
 expected_packages={p['sha256']:p['bytes'] for p in ctx['packages']};fixture_dir=repo/'tools/DnnDiagnosticsProbe/Fixtures'
 for x in rows:
  p,q,t=x['platform'],x['profile'],x['framework'];o=x['outputs'];full=q=='full'
  runtime='8.0.31' if p=='windows' and t=='net8.0' else '8.0.34' if t=='net8.0' else '10.0.12'
  need(x['sourceCommit']==MEASUREMENT and x['buildExitCode']==x['exitCode']==0 and x['runtimeVersion']==runtime and x['runtimeConfigGeneratedVersion']==runtime and x['rollForward']=='Disable','diagnostic consumer execution')
  need(o['status']=='passed' and o['profile']==q and o['runtimeVersion']==runtime and o['architecture']=='X64' and o['nativeOpenCvVersion']=='5.1.0' and o['nativeAbiVersion']==1,'diagnostic actual runtime')
  need(o['managedChecks']==119 and o['rejectedPrefixes']==300 and o['admissionRejections']==20 and o['successfulInferences']==(19 if full else 0) and o['coreRecoveries']==(3 if full else 2),'diagnostic measured counts')
  need(o['nativeRebuilt'] is False and o['stableApiPromoted'] is False and o['modelAccuracyProven'] is False and o['apiSha256']==ctx['api'][t],'diagnostic API/package boundaries')
  need(len(x['cachedArchives'])==2 and len({a['sha256'] for a in x['cachedArchives']})==2 and all(expected_packages.get(a['sha256'])==a['bytes'] for a in x['cachedArchives']),'diagnostic cached packages')
  need(ctx['old']['managedPackage']['sha256'] in {a['sha256'] for a in x['cachedArchives']},'diagnostic managed candidate')
  expected_runtime=next(a for a in ctx['old']['nativePackages'] if a['platform']==p and a['profile']==q)
  need(expected_runtime['sha256'] in {a['sha256'] for a in x['cachedArchives']},'diagnostic exact profile package')
  loaded=o['native'];need(len(loaded)==(18 if full else 7),'diagnostic loaded native count')
  names=[PurePosixPath(a['path'].replace('\\','/')).name for a in loaded]
  need(len(names)==len(set(names)) and set(names)=={k[2] for k in ctx['allow'] if k[:2]==(p,q)},'diagnostic loaded native names')
  for a,n in zip(loaded,names):need((a['sha256'],a['bytes'])==ctx['allow'][(p,q,n)],'diagnostic loaded native hash')
  for a in loaded:
   path=a['path'].replace('\\','/');part='/build/'+p+'-'+q+'-'+t+'/bin/DnnDiagnosticsProbe/'
   need(part in path and '..' not in PurePosixPath(path).parts,'diagnostic loaded output path')
  reports=o['reports'];need(len(reports)==(7 if full else 2),'diagnostic report count')
  for i,r in enumerate(reports):
   name=(['identity','qdq','per-channel','identity','unsupported','identity','identity'] if full else ['identity','qdq'])[i]
   spec=json.loads((fixture_dir/(name+'.probe.json')).read_bytes())
   need(r['schemaVersion']==1 and r['status']=='internal-diagnostic-prototype' and r['modelSha256']==spec['modelSha256'] and r['requestedBackend']=='OpenCV' and r['requestedTarget']==('Cuda' if full and i==3 else 'Cpu'),'diagnostic report request identity')
   need(r['backendVerified'] is False and r['effectiveBackend'] is None and r['effectiveTarget'] is None and r['arbitraryModelAccuracyProven'] is False and r['verificationScope']=='fixed-model-outputs-only','diagnostic invented device/accuracy claim')
   need(r['admissionFailure'] is None and r['nativeAttempted'] is True,'diagnostic fixture admission')
   metadata=r['metadata'];need(metadata['onnxOpset']==13 and metadata['externalDataPresent'] is False and metadata['nestedGraphsPresent'] is False and metadata['uninspectedTensorStoragePresent'] is False,'diagnostic inspection scope')
   facts=metadata['quantization']
   if name in ['qdq','per-channel']:
    need(len(facts)==2,'diagnostic quantization fact count')
    for f,op in zip(facts,['QuantizeLinear','DequantizeLinear']):
     need(f['operation']==op and f['state']=='Declared' and f['dtype']=='uint8' and f['signed'] is False and f['scaleSource']==f['zeroPointSource']=='model' and f['unknownReason'] is None,'diagnostic quantization attribution')
     need(f['scales']==([0.5] if name=='qdq' else [0.5,2]) and f['zeroPoints']==([128] if name=='qdq' else [128,10]),'diagnostic quantization values')
     need(f['axis']==(None if name=='qdq' else 0) and f['axisLengthValidated'] is (name=='per-channel') and f['axisSource']==(None if name=='qdq' else 'model'),'diagnostic quantization axis')
   else:need(facts==[],'diagnostic invented quantization defaults')
   if not full:
    need(r['state']==r['backendState']=='Declared' and r['outcome']=='runtime-unavailable' and r['fixedFixtureVerified'] is False and r['modelFailure'] is None and r['availabilityFailure'] in ['dnn-entrypoint-unavailable','native-backend-query-rejected'] and r['outputs']==[] and r['requestedPairAvailable'] is False and r['fallbackStatus']=='not-executed','diagnostic Mini/module distinction');continue
   need(r['availableTargets']==['Cpu'],'diagnostic advertised CPU target')
   if i==3:
    need(r['requestedPairAvailable'] is False and r['state']==r['backendState']=='Declared' and r['outcome']=='target-unavailable' and r['availabilityFailure']=='requested-target-not-advertised' and r['fixedFixtureVerified'] is False and r['modelFailure'] is None and r['outputs']==[] and r['fallbackStatus']=='not-executed','diagnostic target/fallback distinction');continue
   need(r['requestedPairAvailable'] is True and r['backendState']=='Available' and r['availabilityFailure'] is None,'diagnostic available/model distinction')
   if i in [4,5]:
    failure=r['modelFailure'];need(r['state']=='ModelFailure' and r['outcome']=='model-rejected' and r['fixedFixtureVerified'] is False,'diagnostic model failure state')
    need(failure==dict(layerName=None,layerId=None,operationType=None,stage='finalize' if i==4 else 'forward',reason='native-model-finalize-rejected' if i==4 else 'output-contract-mismatch'),'diagnostic bounded failure reason');continue
   verified=i<3;need(r['fixedFixtureVerified'] is verified and r['state']==('Verified' if verified else 'Available') and r['modelFailure'] is None and r['fallbackStatus']=='unobserved-no-native-effective-target-query','diagnostic verification boundary')
   need(r['outcome']==('fixed-model-fixture-verified' if verified else 'executed-effective-target-unproven'),'diagnostic output verification outcome')
   need(len(r['outputs'])==len(spec['expectedOutputs']),'diagnostic output count')
   for actual,expected in zip(r['outputs'],spec['expectedOutputs']):
    need(actual==dict(name=expected['name'],dtype=expected['dtype'],rank=2,shape=expected['shape'],elements=expected['shape'][0]*expected['shape'][1],sha256=expected['sha256']),'diagnostic actual output contract')
def validate(record,files,ctx,repo):
 rows=json.loads(files['consumers.json']);validate_rows(record,rows,ctx,repo)
 harness=files['audit/Measure-DnnDiagnostics51Consumers.py']
 need(canonical(harness)==canonical((repo/'scripts/Measure-DnnDiagnostics51Consumers.py').read_bytes()),'diagnostic measurement harness')
 regeneration=json.loads(files['audit/fixture-regeneration.json'])
 names=sorted(p.name for p in (repo/'tools/DnnDiagnosticsProbe/Fixtures').iterdir() if p.suffix=='.json' or p.name.endswith('.onnx.base64'))
 need(regeneration==dict(status='independently-regenerated-and-compared',files=[row(n,canonical((repo/'tools/DnnDiagnosticsProbe/Fixtures'/n).read_bytes())) for n in names]),'diagnostic fixture regeneration')
 for x in rows:
  need(x['measurementToolSha256']==sha(harness),'diagnostic executed harness hash')
  label=x['platform']+'-'+x['profile']+'-'+x['framework'];root='consumers/'+label+'/'
  need(json.loads(files[root+'stdout.json'])==x['outputs'] and sha(files[root+'stdout.json'])==x['stdoutSha256'] and sha(files[root+'stderr.log'])==x['stderrSha256'],'diagnostic raw execution binding')
  need(sha(files[root+'tool.dll'])==x['assemblySha256']==x['outputs']['assemblySha256'],'diagnostic actual tool assembly')
  config=json.loads(files[root+'runtimeconfig.json'])['runtimeOptions'];need(config['framework']['version']==x['runtimeVersion'] and config['rollForward']=='Disable','diagnostic runtime config')
def negatives(record,files,ctx,repo):
 rows=json.loads(files['consumers.json']);cases=[]
 def case(name,edit):
  r=copy.deepcopy(record);x=copy.deepcopy(rows);edit(r,x)
  try:validate_rows(r,x,ctx,repo)
  except (ValueError,KeyError,TypeError,IndexError):cases.append(name)
  else:raise ValueError('accepted diagnostic negative: '+name)
 case('missing-consumer',lambda r,x:x.pop())
 case('duplicate-consumer',lambda r,x:x.__setitem__(1,copy.deepcopy(x[0])))
 case('wrong-runtime',lambda r,x:x[0].__setitem__('runtimeVersion','8.0.0'))
 case('roll-forward',lambda r,x:x[0].__setitem__('rollForward','LatestPatch'))
 case('wrong-native',lambda r,x:x[0]['outputs']['native'][0].__setitem__('sha256','0'*64))
 case('wrong-api',lambda r,x:x[0]['outputs'].__setitem__('apiSha256','0'*64))
 case('wrong-package',lambda r,x:x[0]['cachedArchives'][0].__setitem__('sha256','0'*64))
 case('wrong-package-size',lambda r,x:x[0]['cachedArchives'][0].__setitem__('bytes',0))
 case('native-outside-output',lambda r,x:x[0]['outputs']['native'][0].__setitem__('path','/other/native.dll'))
 case('no-prefix-rejections',lambda r,x:x[0]['outputs'].__setitem__('rejectedPrefixes',0))
 case('no-admission-rejections',lambda r,x:x[0]['outputs'].__setitem__('admissionRejections',0))
 case('no-native-execution',lambda r,x:x[0]['outputs'].__setitem__('successfulInferences',0))
 for field,value in [('backendVerified',True),('effectiveBackend','OpenCV'),('effectiveTarget','Cpu'),('arbitraryModelAccuracyProven',True),('verificationScope','all-models')]:
  case('false-'+field,lambda r,x,f=field,v=value:x[0]['outputs']['reports'][0].__setitem__(f,v))
 case('missing-scale',lambda r,x:x[0]['outputs']['reports'][1]['metadata']['quantization'][0].__setitem__('scales',None))
 case('invented-zero',lambda r,x:x[0]['outputs']['reports'][1]['metadata']['quantization'][0].__setitem__('zeroPoints',[0]))
 case('wrong-axis',lambda r,x:x[0]['outputs']['reports'][2]['metadata']['quantization'][0].__setitem__('axis',1))
 case('false-target-success',lambda r,x:x[0]['outputs']['reports'][3].__setitem__('fixedFixtureVerified',True))
 case('silent-fallback',lambda r,x:x[0]['outputs']['reports'][3].__setitem__('fallbackStatus','verified-cpu-fallback'))
 case('invented-layer-id',lambda r,x:x[0]['outputs']['reports'][4]['modelFailure'].__setitem__('layerId',1))
 case('raw-failure-reason',lambda r,x:x[0]['outputs']['reports'][4]['modelFailure'].__setitem__('reason','private/path/model'))
 case('wrong-output-hash',lambda r,x:x[0]['outputs']['reports'][1]['outputs'][0].__setitem__('sha256','0'*64))
 case('missing-output',lambda r,x:x[0]['outputs']['reports'][1]['outputs'].pop())
 case('no-contract-verified',lambda r,x:x[0]['outputs']['reports'][6].__setitem__('fixedFixtureVerified',True))
 case('mini-model-failure',lambda r,x:x[2]['outputs']['reports'][0].__setitem__('state','ModelFailure'))
 for key in LIMITS:case('promotion-'+key,lambda r,x,k=key:r['limits'].__setitem__(k,True))
 case('nonboolean-limit',lambda r,x:r['limits'].__setitem__('publicationAllowed',0))
 case('coverage-drift',lambda r,x:r['coverage'].__setitem__('consumers',9))
 return cases
def check(repo):
 record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes());ctx=context(repo);validate_sources(repo,record,ctx)
 files=unpack(record,repo);validate(record,files,ctx,repo);cases=negatives(record,files,ctx,repo)
 print('DNN_DIAGNOSTICS_51_EVIDENCE_OK consumers=8 managed_checks_per_consumer=119 truncated_prefixes_per_consumer=300 native_files=100 semantic_negatives='+str(len(cases))+' backend_verified=false native_rebuilt=false')
 return record,files
if __name__=='__main__':
 p=argparse.ArgumentParser();p.add_argument('--repository-root',type=Path,required=True);a=p.parse_args();check(a.repository_root.resolve())
