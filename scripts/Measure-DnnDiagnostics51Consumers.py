"""Measure the frozen internal diagnostic tool using exact isolated candidate packages."""
import argparse,hashlib,json,os,subprocess,zipfile
from pathlib import Path, PurePosixPath

def sha(path):
 with path.open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()
def run(repo,work,container):
 commit=subprocess.check_output(['git','-C',str(repo),'rev-parse','HEAD'],text=True).strip()
 assert not subprocess.check_output(['git','-C',str(repo),'status','--porcelain']).strip(),'Freeze the measurement harness first'
 feed=work/'feed'; rows=[]
 for platform in ['windows','linux']:
  for profile in ['full','mini']:
   for tfm,runtime in [('net8.0','8.0.31' if platform=='windows' else '8.0.34'),('net10.0','10.0.12')]:
    label=platform+'-'+profile+'-'+tfm; output=work/'build'/label; cache=work/'cache'/label
    package='JYPPX.OpenCV.runtime.'+('win-x64' if platform=='windows' else 'linux-x64.preview')+('.mini' if profile=='mini' else '')
    version='5.1.0' if platform=='windows' else '5.1.0-libpng.8488544'
    env=dict(os.environ,TEMP=str(work/'tmp'),TMP=str(work/'tmp'),NUGET_PACKAGES=str(cache),
      NUGET_HTTP_CACHE_PATH=str(work/'nuget-http'),NUGET_SCRATCH=str(work/'nuget-scratch'),DOTNET_CLI_HOME=str(work/'dotnet-cli'),
      DOTNET_CLI_TELEMETRY_OPTOUT='1',MSBUILDDISABLENODEREUSE='1',DOTNET_CLI_USE_MSBUILD_SERVER='0',UseSharedCompilation='false')
    env.pop('RestoreFallbackFolders',None)
    command=['dotnet','build',str(repo/'tools/DnnDiagnosticsProbe/DnnDiagnosticsProbe.csproj'),'-c','Release','-f',tfm,
      '--artifacts-path',str(output),'-p:TargetFrameworks='+tfm,'-p:MeasuredRuntime='+runtime,'-p:SelfContained=false',
      '-p:RuntimeIdentifier='+('win-x64' if platform=='windows' else 'linux-x64'),
      '-p:DiagnosticsRuntimePackageId='+package,'-p:DiagnosticsRuntimePackageVersion='+version,
      '-p:RestoreSources='+str(feed),'-p:RestorePackagesPath='+str(cache),'-p:RestoreFallbackFolders=','-p:NuGetAudit=false']
    with (work/('build-'+label+'.log')).open('wb') as log:built=subprocess.run(command,env=env,stdout=log,stderr=subprocess.STDOUT)
    assert built.returncode==0,'Build failed: '+label
    assembly=next((output/'bin').rglob('DnnDiagnosticsProbe.dll'));config=assembly.with_suffix('.runtimeconfig.json')
    original=config.read_bytes();value=json.loads(original)
    generated=value['runtimeOptions']['framework']['version'];roll=value['runtimeOptions']['rollForward']
    assert generated==runtime and roll=='Disable',f'Exact CLR was not selected: {label}: {generated}/{roll}'
    args=['dotnet',str(assembly),'check',str(repo/'tools/DnnDiagnosticsProbe/Fixtures'),profile]
    if platform=='linux':args=['docker','exec','-w','/evidence',container,'dotnet','/evidence/'+assembly.relative_to(work).as_posix(),'check','/main/tools/DnnDiagnosticsProbe/Fixtures',profile]
    stdout=work/('consumer-'+label+'.json');stderr=work/('consumer-'+label+'.stderr.log')
    with stdout.open('wb') as out,stderr.open('wb') as err:checked=subprocess.run(args,env=env,stdout=out,stderr=err,timeout=60)
    assert checked.returncode==0,'Diagnostic checks failed: '+label+' '+stdout.read_text(errors='replace')[:1000]
    report=json.loads(stdout.read_bytes()); assert report['status']=='passed' and report['runtimeVersion']==runtime and report['architecture']=='X64'
    assert report['managedChecks']==119 and report['rejectedPrefixes']==300 and report['admissionRejections']==20
    assert report['successfulInferences']==(19 if profile=='full' else 0) and report['coreRecoveries']==(3 if profile=='full' else 2)
    assert report['nativeOpenCvVersion']=='5.1.0' and report['nativeAbiVersion']==1
    archives=[dict(path=p.relative_to(cache).as_posix(),bytes=p.stat().st_size,sha256=sha(p)) for p in sorted(cache.rglob('*.nupkg'))]
    expected=[feed/'JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',feed/(package+'.'+version+'.nupkg')]
    assert len(archives)==2 and sorted(x['sha256'] for x in archives)==sorted(sha(p) for p in expected)
    with zipfile.ZipFile(expected[0]) as z:
     api=[n for n in z.namelist() if n.startswith('lib/'+tfm+'/') and n.endswith('.dll')];assert len(api)==1
     assert hashlib.sha256(z.read(api[0])).hexdigest()==report['apiSha256']
    with zipfile.ZipFile(expected[1]) as z:
     native={PurePosixPath(n).name:hashlib.sha256(z.read(n)).hexdigest() for n in z.namelist() if '/native/' in n and not n.endswith('/')}
    assert report['native'],'No actual loaded libraries'
    for entry in report['native']:
     name=PurePosixPath(entry['path'].replace('\\','/')).name; assert native[name]==entry['sha256']
     if platform=='linux':
      assert entry['path'].startswith('/evidence/'); relative=PurePosixPath(entry['path'][len('/evidence/'):]);assert '..' not in relative.parts
      p=work/str(relative)
     else:p=Path(entry['path'])
     assert p.resolve().is_relative_to(assembly.parent.resolve()) and p.stat().st_size==entry['bytes'] and sha(p)==entry['sha256']
     b=p.read_bytes();assert (b[:2]==b'MZ' and int.from_bytes(b[int.from_bytes(b[60:64],'little')+4:][:2],'little')==0x8664) if platform=='windows' else (b[:5]==b'\x7fELF\x02' and int.from_bytes(b[18:20],'little')==62)
    rows.append(dict(platform=platform,profile=profile,framework=tfm,runtimeVersion=runtime,sourceCommit=commit,
      measurementToolSha256=sha(Path(__file__)),buildCommand=command,command=args,buildExitCode=built.returncode,exitCode=checked.returncode,
      runtimeConfigGeneratedVersion=generated,rollForward=roll,outputs=report,cachedArchives=archives,
      assemblyPath=assembly.relative_to(work).as_posix(),assemblySha256=sha(assembly),stdoutSha256=sha(stdout),stderrSha256=sha(stderr),
      nugetAudit='disabled-for-isolated-offline-feed'))
    (work/'consumers.json').write_text(json.dumps(rows,indent=2)+'\n',encoding='utf-8')
    print('DIAGNOSTICS_CONSUMER_OK '+label,flush=True)
if __name__=='__main__':
 p=argparse.ArgumentParser();p.add_argument('--repository-root',type=Path,required=True);p.add_argument('--work-root',type=Path,required=True);p.add_argument('--container',required=True)
 a=p.parse_args();run(a.repository_root.resolve(),a.work_root.resolve(),a.container)
