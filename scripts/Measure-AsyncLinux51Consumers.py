from pathlib import Path
import hashlib,json,os,subprocess,zipfile,shutil
r=Path(__file__).resolve().parents[1];w=r/'artifacts/async-linux51-work'
NAME='opencv51-async-linux-validation';PRODUCER='opencv51-linux-producer-7cba98b'
def sha(p):
 with p.open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()
def command(args,log):
 with (w/log).open('wb') as out:result=subprocess.run(args,stdout=out,stderr=subprocess.STDOUT)
 if result.returncode:raise RuntimeError('Command failed: '+log)
 return result.returncode
old=r/'artifacts/libpng51-default-runtime/delivery/OpenCV-CSharp-API-5.1.0-libpng-x64-candidates.zip'
with zipfile.ZipFile(old) as z:
 for profile in ['', '.mini']:
  n='JYPPX.OpenCV.runtime.linux-x64.preview'+profile+'.5.1.0-libpng.8488544.nupkg'
  (w/'feed'/n).write_bytes(z.read('feed/'+n))
  (w/'spdx'/(n+'.spdx.json')).write_bytes(z.read('spdx/'+n+'.spdx.json'))
shutil.copyfile(r/'artifacts/async-public51-work/packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',w/'feed/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg')
shutil.copyfile(r/'artifacts/async-public51-work/spdx/managed.spdx.json',w/'spdx/managed.spdx.json')
for n in ['eight-frames.avi','bad-second-frame.avi','mutation.json','independent-corruption.json']:
 shutil.copyfile(r/'artifacts/async-public51-work/fixtures'/n,w/'fixtures'/n)
producer=json.loads(subprocess.check_output(['docker','inspect',PRODUCER]))[0]
if not producer['State']['Running']:subprocess.run(['docker','start',PRODUCER],check=True,capture_output=True)
previous=json.loads((r/'artifacts/async-public51-work/linux-container.json').read_bytes())
args=[v.replace('opencv51-async-public-validation',NAME).replace(str(r/'artifacts/async-public51-work'),str(w))
 .replace('7660033af2e467b9098d0383370a7b0328595689715ec17eb77305811b6d8e6d',producer['Id']) for v in previous['arguments']]
existing=subprocess.run(['docker','inspect',NAME],capture_output=True,text=True)
if existing.returncode==0:
 current=json.loads(existing.stdout)[0];assert current['State']['Running'] and current['Id']==json.loads((w/'linux-container.json').read_bytes())['id']
 identifier=current['Id']
else:identifier=subprocess.check_output(['docker',*args],text=True).strip()
(w/'linux-container.json').write_text(json.dumps(dict(id=identifier,arguments=args,temporaryOutputWithinEWorkspace=True,
 sourceCheckoutInRam=True,producerIsolationClaimed=False),indent=2)+'\n',encoding='utf-8')
command(['docker','exec',NAME,'dotnet','--list-runtimes'],'linux-runtimes.log')
command(['docker','exec',NAME,'cat','/etc/os-release'],'linux-os-release.log')
execution_source=subprocess.check_output(['git','-C',str(r),'rev-parse','HEAD'],text=True).strip()
rows=[]
for profile in ['full','mini']:
 source=w/'consumer-source'/profile;source.mkdir(parents=True,exist_ok=True)
 for n in ['Consumer.csproj','Program.cs']:shutil.copyfile(r/'scripts/fixtures/async-linux51-consumer'/n,source/n)
 (source/'NuGet.Config').write_text('<?xml version="1.0" encoding="utf-8"?>\n<configuration><packageSources><clear/><add key="preview" value="'+str(w/'feed')+'"/></packageSources><fallbackPackageFolders><clear/></fallbackPackageFolders></configuration>\n',encoding='utf-8')
 for tfm,runtime in [('net8.0','8.0.34'),('net10.0','10.0.12')]:
  label=profile+'-'+tfm;build=w/'consumer-build'/label;cache=w/'consumer-nuget'/label
  package='JYPPX.OpenCV.runtime.linux-x64.preview'+('.mini' if profile=='mini' else '')
  build_cmd=['dotnet','build',str(source/'Consumer.csproj'),'-c','Release','-f',tfm,'--artifacts-path',str(build),
   '-p:TargetFrameworks='+tfm,'-p:PreviewRuntimePackageId='+package,'-p:RestorePackagesPath='+str(cache),'-p:RestoreFallbackFolders=','-p:NuGetAudit=false']
  command(build_cmd,'build-'+label+'.log')
  assembly=next((build/'bin/Consumer').rglob('AsyncLinuxFilePreviewConsumer.dll'));base=assembly.parent
  config=base/'AsyncLinuxFilePreviewConsumer.runtimeconfig.json';value=json.loads(config.read_bytes())
  value['runtimeOptions']['framework']['version']=runtime;value['runtimeOptions']['rollForward']='Disable'
  config.write_text(json.dumps(value,indent=2)+'\n',encoding='utf-8')
  shutil.copyfile(config,w/('runtimeconfig-'+label+'.json'))
  linux_assembly='/evidence/'+assembly.relative_to(w).as_posix()
  run=['docker','exec','-w','/evidence',NAME,'dotnet',linux_assembly,'/evidence/fixtures',profile]
  with (w/('consumer-'+label+'.stdout.json')).open('wb') as out,(w/('consumer-'+label+'.stderr.log')).open('wb') as error:
   execution=subprocess.run(run,stdout=out,stderr=error)
  if execution.returncode:raise RuntimeError('Linux consumer failed '+label)
  output=json.loads((w/('consumer-'+label+'.stdout.json')).read_bytes())
  require_cache=[dict(path=p.relative_to(cache).as_posix(),bytes=p.stat().st_size,sha256=sha(p)) for p in sorted(cache.rglob('*.nupkg'))]
  rows.append(dict(profile=profile,framework=tfm,executionSourceCommit=execution_source,buildCommand=build_cmd,command=run,buildExitCode=0,consumerExitCode=0,
   outputs=output,consumerAssembly=dict(path=assembly.relative_to(w).as_posix(),bytes=assembly.stat().st_size,sha256=sha(assembly)),
   cachedArchives=require_cache,nugetAudit='disabled-for-isolated-offline-feed'))
  (w/'package-consumers.json').write_text(json.dumps(rows,indent=2)+'\n',encoding='utf-8')
  print('LINUX_PUBLIC_CONSUMER_OK '+label,flush=True)
