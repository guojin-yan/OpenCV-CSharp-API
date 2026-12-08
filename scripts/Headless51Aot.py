"""Publish original headless packages with AOT and run without SDK, CLR or network."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess

import HostedLinux51Aot as aot
import Linux51Security as s

PARENT = 'packaging/release/opencv-5.1.0-hosted-linux-headless-evidence.json'
PACKAGE_COMMIT = '6f9402c0e02c122a270ba73fcbb1aa657960e19b'
PACKAGE_RUN = 47758350699
SDK = '10.0.401'
RUNTIME = '10.0.15'
IMAGES = {
    'ubuntu22': 'ubuntu:22.04@sha256:0e0a0fc6d18feda9db1590da249ac93e8d5abfea8f4c3c0c849ce512b5ef8982',
    'ubuntu24': 'ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b',
    'debian12': 'debian:12@sha256:9344f8b8992482f80cba753f323adeaf17690076c095ccff6cc9536be98185dc',
}
LIMITS = dict.fromkeys(('upstreamRebuilt','packagesRepacked','hostedAotValidated','cameraNetworkValidated',
                       'timedOutBackendRecoveryValidated','arm64Validated','activeIdentityPromoted',
                       'publicationAllowed','allRidsRemediated','completeThirdPartyReview','finalReleaseSbomApproved'),False)
SOURCES = ['scripts/Headless51Aot.py','scripts/HostedLinux51Aot.py','scripts/Linux51Security.py',
           'tools/HeadlessAotPackageSmoke/Program.cs','tools/HeadlessAotPackageSmoke/consumer.csproj.in']


def manifest(root):
    return [s.file_row(p,root) for p in sorted(root.rglob('*')) if p.is_file()]


def invoke(command,prefix,cwd=None,env=None,timeout=900):
    try:
        result=subprocess.run([str(v) for v in command],cwd=cwd,env=env,capture_output=True,timeout=timeout)
    except subprocess.TimeoutExpired as error:
        Path(str(prefix)+'.stdout.log').write_bytes(error.stdout or b'')
        Path(str(prefix)+'.stderr.log').write_bytes(error.stderr or b'')
        raise
    Path(str(prefix)+'.stdout.log').write_bytes(result.stdout)
    Path(str(prefix)+'.stderr.log').write_bytes(result.stderr)
    s.require(result.returncode==0,'Command failed: '+str(command[0])+'\n'+(result.stdout+result.stderr).decode(errors='replace')[-5000:])
    return result.stdout.decode()


def environment(consumer=False):
    s.require(platform.system()=='Linux' and platform.machine()=='x86_64','Native Linux x64 required')
    s.require(not any(k in os.environ for k in ['DISPLAY','WAYLAND_DISPLAY','LD_LIBRARY_PATH','LD_PRELOAD','LD_AUDIT'])
              and not any(k.startswith(('OPENCV_','OpenCvSharp')) for k in os.environ),'Loader/display override forbidden')
    if consumer:
        tools=['dotnet','pwsh','gcc','g++','clang','clang++','cc','c++','cmake','ninja']
        paths=['/workspace','/repository','/repo-input','/upstream-input','/opt/dotnet','/opt/powershell','/aot-work','/tmp/.X11-unix']
        s.require(not any(shutil.which(t) for t in tools) and not any(Path(p).exists() for p in paths),
                  'SDK/compiler/producer/display present in isolated consumer')
        routes=Path('/proc/net/route').read_text().splitlines()[1:]
        s.require(not routes,'Consumer must be disconnected before AOT execution')
        packages=subprocess.check_output(['dpkg-query','--show'],text=True)
        s.require(not re.search(r'^(?:libgtk|libgdk|libqt|libx11|libxext|libwayland)',packages,re.M|re.I),'GUI runtime packages forbidden')


def validate_inputs(inputs,kit):
    s.require(inputs['schemaVersion']==1 and inputs['profile'] in ['full','mini']
              and inputs['packageSourceCommit']==PACKAGE_COMMIT and inputs['packageRunId']==PACKAGE_RUN
              and inputs['limits']==LIMITS,'Bound original headless AOT scope differs')
    s.require(inputs['sourceFiles']==[s.file_row(kit/'source'/r['path'],kit/'source') for r in inputs['sourceFiles']],
              'Actual AOT tool inputs differ from retained snapshot')
    s.require(set(r['path'] for r in inputs['sourceFiles'])==set(SOURCES),'Complete measured AOT source set required')
    for row in inputs['packages']:
        s.require(s.file_row(kit/'packages'/row['path'],kit/'packages')=={k:row[k] for k in ['path','bytes','sha256']},
                  'Original package feed differs')
    s.require({r['profile'] for r in inputs['packages']}=={'managed',inputs['profile']} and len(inputs['packages'])==2,
              'Exactly managed and selected runtime packages required')
    package=next(r for r in inputs['packages'] if r['profile']!='managed')
    s.require(package['id']=='JYPPX.OpenCV.runtime.linux-x64.preview'+('.mini' if inputs['profile']=='mini' else '')
              and package['version']=='5.1.0-headless.6f9402c','Exact original headless package identity required')
    files=s.unzip((kit/'packages'/package['path']).read_bytes())
    native={Path(n).name:b for n,b in files.items() if n.startswith('runtimes/linux-x64/native/')}
    s.require(len(native)==(49 if inputs['profile']=='full' else 19)
              and [s.row(b,n) for n,b in sorted(native.items())]==inputs['nativeFiles'],'Original headless native closure differs')
    return native


def build(kit,out):
    environment();inputs=s.read(kit/'inputs.json');native=validate_inputs(inputs,kit)
    release=dict(line.split('=',1) for line in Path('/etc/os-release').read_text().splitlines() if '=' in line)
    s.require(release['ID']=='ubuntu' and release['VERSION_ID'].strip('"')=='22.04'
              and subprocess.check_output(['getconf','GNU_LIBC_VERSION']).strip()==b'glibc 2.35','Native Ubuntu 22.04 AOT producer required')
    s.require(not out.exists(),'Preserve previous AOT build attempts');out.mkdir(parents=True)
    work=Path('/aot-work');s.require(not work.exists(),'Fresh AOT project and NuGet cache required');work.mkdir()
    env={**os.environ,'DOTNET_ROOT':'/opt/dotnet','DOTNET_CLI_TELEMETRY_OPTOUT':'1','DOTNET_NOLOGO':'1',
         'DOTNET_SKIP_FIRST_TIME_EXPERIENCE':'1','DOTNET_MULTILEVEL_LOOKUP':'0','DOTNET_PROCESSOR_COUNT':'2','NUGET_PACKAGES':str(work/'nuget')}
    dotnet='/opt/dotnet/dotnet'
    s.require(subprocess.check_output([dotnet,'--version'],env=env).decode().strip()==SDK,'Pinned AOT SDK required')
    package=next(r for r in inputs['packages'] if r['profile']!='managed')
    project=(kit/'source/tools/HeadlessAotPackageSmoke/consumer.csproj.in').read_text().replace('__RID__','linux-x64').replace('__RUNTIME_PACKAGE__',package['id'])
    (work/'Consumer.csproj').write_text(project)
    shutil.copyfile(kit/'source/tools/HeadlessAotPackageSmoke/Program.cs',work/'Program.cs')
    s.save(work/'global.json',dict(sdk=dict(version=SDK,rollForward='disable')))
    (work/'NuGet.Config').write_text('''<configuration><packageSources><clear/><add key="local" value="/kit/packages"/><add key="nuget" value="https://api.nuget.org/v3/index.json"/></packageSources><packageSourceMapping><packageSource key="local"><package pattern="JYPPX.*"/></packageSource><packageSource key="nuget"><package pattern="Microsoft.*"/><package pattern="runtime.*"/><package pattern="System.*"/></packageSource></packageSourceMapping></configuration>''')
    invoke([dotnet,'restore','Consumer.csproj','--configfile','NuGet.Config','--no-cache'],out/'restore',work,env)
    assets=s.read(work/'obj/project.assets.json')
    for name in ['Microsoft.DotNet.ILCompiler','runtime.linux-x64.Microsoft.DotNet.ILCompiler','Microsoft.NET.ILLink.Tasks']:
        s.require(name+'/'+RUNTIME in assets['libraries'],'Pinned AOT compiler/linker required')
    invoke([dotnet,'publish','Consumer.csproj','--no-restore','-c','Release','-o',out/'publish'],out/'publish',work,env)
    logs=b'\n'.join(p.read_bytes() for p in out.glob('*.log'))
    s.require(not re.search(rb'\bwarning\s+(?:IL|NU|CS|NETSDK)\d+\s*:',logs,re.I),'AOT restore/publish warning requires review')
    publish=out/'publish';executable=publish/'HostedLinuxAotConsumer'
    s.require(executable.is_file() and not list(publish.glob('*.dll')),'Actual NativeAOT executable required')
    s.require({p.name for p in publish.glob('*.so*')}==set(native),'AOT publish changed native closure')
    for name,raw in native.items():s.require((publish/name).read_bytes()==raw,'Published native bytes differ from original package')
    spec=dict(name='x64');ceilings={'GLIBC':'2.35','GLIBCXX':'3.4.30','CXXABI':'1.3.13'}
    elf_rows=[]
    for path in sorted(publish.iterdir()):
        if path.name==executable.name or path.name=='libJYPPX.OpenCV.Native.so' or path.name.endswith('.so.5.1.0'):
            raw=invoke(['readelf','-hW','-lW','-dW','--version-info','-W',path],out/('readelf-'+path.name))
            measured=aot.elf_evidence(path,spec,ceilings)
            s.require(not any(re.search(r'lib(?:gtk|gdk|Qt|X11|Xext|wayland|opencv_highgui)|coreclr|hostfxr|clrjit',n) for n in measured['needed']),
                      'GUI or external CLR dependency forbidden')
            if path!=executable:s.require(measured['rpaths']==['$ORIGIN'],'Native loader origin differs')
            elf_rows.append(dict(file=s.file_row(path,publish),elf=measured,raw=s.row(raw.encode(),'readelf-'+path.name+'.stdout.log')))
    restored=[]
    for package in inputs['packages']:
        paths=list((work/'nuget').rglob(package['path'].lower()))
        s.require(len(paths)==1 and paths[0].read_bytes()==(kit/'packages'/package['path']).read_bytes(),'NuGet restored different original bytes')
        restored.append(s.file_row(paths[0],work/'nuget'))
    for name in ['Consumer.csproj','Program.cs','NuGet.Config','global.json']:shutil.copyfile(work/name,out/name)
    shutil.copyfile(work/'obj/project.assets.json',out/'project.assets.json')
    s.save(out/'producer.json',dict(status='verified-local-headless-aot-publish',profile=inputs['profile'],sdk=SDK,runtime=RUNTIME,
           publishAot=True,publishTrimmed=True,trimMode='partial',publishSingleFile=True,selfContained=True,
           warningCount=0,nugetAuditEnabled=True,freshCache=True,restoredPackages=restored,sourceInputs=inputs,
           publishedFiles=manifest(publish),elfFiles=elf_rows,osRelease=Path('/etc/os-release').read_text(),
           clang=subprocess.check_output(['clang','--version'],text=True),limits=LIMITS))
    print('HEADLESS_51_AOT_BUILD_OK profile='+inputs['profile']+' warnings=0',flush=True)


def parse_result(stdout,profile):
    lines=stdout.splitlines();s.require(lines[0]=='HEADLESS_LINUX_AOT_SMOKE_START' and lines[-1]=='HEADLESS_LINUX_AOT_SMOKE_OK',
                                       'Complete actual headless NativeAOT execution required')
    fields,loaded={},[]
    for line in lines[1:-1]:
        key,value=line.split('=',1)
        if key=='nativeLoaded':loaded.append(value)
        else:s.require(key not in fields,'Duplicate AOT result field');fields[key]=value
    expected=dict(architecture='X64',profile=profile,openCvVersion='5.1.0',managedPackageVersion='5.1.0',nativeAbi='1',
                  runtimeVersion=RUNTIME,dynamicCodeSupported='false',dynamicCodeCompiled='false',externalClrLoaded='false',
                  guiLibrariesAbsent='true',guiNegativeChecks='6',missingVideoAttempts='2',missingVideoResourcesUnchanged='true',
                  missingVideoFileHandleLeaked='false',pngBytes='71',pngPixelsExact='true',videoBackend='CV_MJPEG',
                  videoFrames='3',videoEof='true',modelSha256='326793cdb2fc2da739a715c3f3ff71d09779b389ad29e56bbfccc4313e900744',
                  dnn='OpenCV-CPU-identity-values-exact' if profile=='full' else 'entrypoint-absent',dnnInferenceCount='2' if profile=='full' else '0')
    for name in ['NamedWindow','DestroyWindow','ImShow','CreateTrackbar','GetCurrentUIFramework','WaitKey']:
        expected['gui'+name]='NOT_LINKED' if profile=='full' else 'entrypoint-absent';expected['gui'+name+'NativeRecovery']='true'
    s.require(all(fields.get(k)==v for k,v in expected.items()),'Actual headless AOT numerical/negative behaviour differs')
    s.require(int(fields['videoMaxError'])<=5 and fields['missingVideoTasksBefore']==fields['missingVideoTasksAfter']
              and fields['missingVideoSocketsBefore']==fields['missingVideoSocketsAfter'],'Headless media/resource result differs')
    s.require(len(loaded)==len(set(loaded))==(17 if profile=='full' else 7)
              and all(Path(p).parent==Path('/consumer/application') for p in loaded),'AOT loader closure differs')
    return fields,loaded


def consume(kit,out):
    environment(True);producer=s.read(kit/'producer.json');inputs=producer['sourceInputs']
    s.require(producer['limits']==LIMITS and producer['status']=='verified-local-headless-aot-publish','Accepted exact AOT producer required')
    s.require(manifest(kit/'publish')==producer['publishedFiles'],'Original published bytes differ')
    s.require(not out.exists() and not Path('/consumer').exists(),'Fresh independent AOT consumer required')
    out.mkdir(parents=True);shutil.copytree(kit/'publish','/consumer/application')
    executable=Path('/consumer/application/HostedLinuxAotConsumer')
    stdout=invoke([executable,inputs['profile'],out,'x64'],out/'execute',timeout=90)
    fields,loaded=parse_result(stdout,inputs['profile'])
    stderr=(out/'execute.stderr.log').read_text().splitlines()
    video=r'\[ WARN:0@\d+(?:\.\d+)?\] global cap\.cpp:\d+ open VIDEOIO\(CV_MJPEG\): backend is generally available but can\x27t be used to capture by name'
    dnn=r'\[ WARN:0@\d+(?:\.\d+)?\] global net_impl_backend\.cpp:\d+ setPreferableTarget Targets are not supported by the new graph engine for now'
    s.require(sum(bool(re.fullmatch(video,line)) for line in stderr)==2
              and sum(bool(re.fullmatch(dnn,line)) for line in stderr)==(1 if inputs['profile']=='full' else 0)
              and len(stderr)==(3 if inputs['profile']=='full' else 2),'Unreviewed AOT native stderr')
    for filename,field in [('pixels.png','pngSha256'),('three-frames.avi','videoSha256')]:
        s.require(s.sha((out/filename).read_bytes())==fields[field],'Actual media file digest differs')
    s.require(manifest(Path('/consumer/application'))==producer['publishedFiles'],'Published bytes changed during AOT execution')
    s.save(out/'consumer.json',dict(status='verified-local-headless-aot-execution',profile=inputs['profile'],results=fields,
           loadedNativeFiles=loaded,publishedFiles=producer['publishedFiles'],stdout=s.file_row(out/'execute.stdout.log',out),
           stderr=s.file_row(out/'execute.stderr.log',out),png=s.file_row(out/'pixels.png',out),video=s.file_row(out/'three-frames.avi',out),
           osRelease=Path('/etc/os-release').read_text(),architecture=platform.machine(),dotnetAbsent=True,compilerAbsent=True,
           producerPathsAbsent=True,loaderOverridesAbsent=True,disconnected=True,exitCode=0,limits=LIMITS))
    print('HEADLESS_51_AOT_CONSUMER_OK profile='+inputs['profile']+' dotnet=false jit=false network=false',flush=True)


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('mode',choices=['build','consume'])
    p.add_argument('--kit',type=Path,required=True);p.add_argument('--output',type=Path,required=True)
    a=p.parse_args();(build if a.mode=='build' else consume)(a.kit.resolve(),a.output.resolve())


if __name__=='__main__':main()
