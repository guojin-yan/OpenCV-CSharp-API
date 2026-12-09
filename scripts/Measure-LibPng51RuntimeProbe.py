"""Check benign PNG decoding and detached stream state in the actual rebuilt libpng archive."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import zipfile


def row(path):
    raw=path.read_bytes()
    return dict(path=str(path),bytes=len(raw),sha256=hashlib.sha256(raw).hexdigest())


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--repository-root',type=Path,required=True);p.add_argument('--source',type=Path,required=True)
    p.add_argument('--build',type=Path,required=True);p.add_argument('--output',type=Path,required=True)
    a=p.parse_args();repo=a.repository_root.resolve();source=a.source.resolve();build=a.build.resolve();out=a.output.resolve()
    if out.exists():raise ValueError('Use a fresh probe output directory')
    out.mkdir(parents=True)
    windows=os.name=='nt';env=dict(os.environ)
    archive=build/('3rdparty/lib/Release/libpng.lib' if windows else '3rdparty/lib/liblibpng.a')
    zlib=build/('3rdparty/lib/Release/zlib.lib' if windows else '3rdparty/lib/libzlib.a')
    if not archive.is_file() or not zlib.is_file():raise ValueError('Actual OpenCV-build codec archives are required')
    if hashlib.sha256((source/'3rdparty/libpng/pngrutil.c').read_bytes().replace(b'\r\n',b'\n')).hexdigest()!='1a493c2e753105bf3a6532156427386cc90f1702db62d69b96b8d90b02a837fe':
        raise ValueError('Actual built source must carry the reviewed upstream fix')
    program=repo/'scripts/fixtures/libpng51-stream/stream_state.c'
    binary=out/('stream_state.exe' if windows else 'stream_state')
    include=[source/'3rdparty/libpng',source/'3rdparty/zlib',build/'3rdparty/zlib']
    if windows:
        batch='C:\\Program Files\\Microsoft Visual Studio\\18\\Community\\Common7\\Tools\\VsDevCmd.bat'
        bootstrap={k:v for k,v in os.environ.items() if k.upper()!='PATH'};bootstrap['PATH']=str(Path(os.environ['SystemRoot'])/'System32')
        raw=subprocess.check_output('cmd.exe /d /s /c ""'+batch+'" -no_logo -arch=x64 -host_arch=x64 >nul && set"',env=bootstrap,text=True,timeout=60)
        env=dict(line.split('=',1) for line in raw.splitlines() if '=' in line and not line.startswith('='));env['VSLANG']='1033'
        compiler=next((Path(d)/'cl.exe' for d in env.get('Path',env.get('PATH','')).split(os.pathsep) if (Path(d)/'cl.exe').is_file()),None)
        if compiler is None:raise ValueError('MSVC x64 compiler unavailable')
        command=[str(compiler),'/nologo','/O2','/MD','/DPNG_INTEL_SSE_OPT=1',*[('/I'+str(d)) for d in include],str(program),str(archive),str(zlib),'/Fe:'+str(binary),'/Fo:'+str(out/'stream_state.obj')]
    else:
        compiler=Path('/usr/bin/cc')
        command=[str(compiler),'-O2','-DPNG_INTEL_SSE_OPT=1',*[arg for d in include for arg in ['-I',str(d)]],str(program),str(archive),str(zlib),'-lm','-o',str(binary)]
    compiled=subprocess.run(command,cwd=out,env=env,capture_output=True,timeout=120)
    (out/'compile.stdout.log').write_bytes(compiled.stdout);(out/'compile.stderr.log').write_bytes(compiled.stderr)
    if compiled.returncode:raise ValueError('Actual-library control did not compile: '+(compiled.stdout+compiled.stderr).decode(errors='replace')[-3000:])
    names=['ztxt.png','itxt.png','iccp.png']
    with zipfile.ZipFile(repo/'packaging/release/opencv-5.1.0-libpng-review/evidence.zip') as z:
        for name in names:(out/name).write_bytes(z.read('fixtures/'+name))
    run_command=[str(binary),*[str(out/n) for n in names]]
    result=subprocess.run(run_command,cwd=out,env=env,capture_output=True,timeout=30)
    (out/'probe.stdout.json').write_bytes(result.stdout);(out/'probe.stderr.log').write_bytes(result.stderr)
    value=json.loads(result.stdout)
    if result.returncode or result.stderr or value['libpngVersion']!='1.6.57' or value['lifecycleContractFailures']!=0 or len(value['rows'])!=3 or not all(x['detached'] and x['pixelsVerified'] for x in value['rows']):
        raise ValueError('Actual rebuilt archive failed benign PNG/state checks')
    headers=[row(f) for d in include for f in sorted(d.glob('*.h'))]
    record=dict(schemaVersion=1,platform='windows-x64' if windows else 'linux-x64',source=row(program),library=row(archive),zlibLibrary=row(zlib),
        compiler=row(compiler),headers=headers,compileCommand=command,compileExitCode=compiled.returncode,runCommand=run_command,
        runExitCode=result.returncode,binary=row(binary),probe=value,invalidInputUsed=False,unsafeReadSequenceUsed=False,
        files=[row(out/n) for n in ['compile.stdout.log','compile.stderr.log','probe.stdout.json','probe.stderr.log',*names]])
    (out/'run.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8',newline='\n')
    print('LIBPNG_ACTUAL_RUNTIME_LIBRARY_OK platform='+record['platform']+' benign_pixels=3 detached_streams=3',flush=True)


if __name__=='__main__':main()
