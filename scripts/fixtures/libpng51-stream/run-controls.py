from pathlib import Path
import hashlib,json,os,platform,subprocess,time
root=Path(__file__).parent
windows=os.name=='nt';env=dict(os.environ)
def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()
if windows:
    batch=Path('C:/Program Files/Microsoft Visual Studio/18/Community/Common7/Tools/VsDevCmd.bat')
    command='cmd.exe /d /s /c ""'+str(batch).replace('/','\\')+'" -no_logo -arch=x64 -host_arch=x64 >nul && set"'
    bootstrap={k:v for k,v in os.environ.items() if k.upper()!='PATH'}
    bootstrap['PATH']=str(Path(os.environ['SystemRoot'])/'System32')
    raw=subprocess.check_output(command,env=bootstrap,text=True,timeout=60)
    env=dict(line.split('=',1) for line in raw.splitlines() if '=' in line and not line.startswith('='))
    env['VSLANG']='1033'
    env['PATH']=str(Path('C:/Program Files/CMake/bin'))+os.pathsep+env['Path' if 'Path' in env else 'PATH']
out=root/('windows-controls' if windows else 'linux-controls');out.mkdir(exist_ok=False)
def run(name,command,cwd,expected=0):
    before=time.monotonic();p=subprocess.run(command,cwd=cwd,env=env,capture_output=True,timeout=240)
    (out/(name+'.stdout.log')).write_bytes(p.stdout);(out/(name+'.stderr.log')).write_bytes(p.stderr)
    row=dict(command=command,exitCode=p.returncode,elapsedSeconds=round(time.monotonic()-before,3))
    (out/(name+'.execution.json')).write_text(json.dumps(row,indent=2)+'\n',encoding='utf-8')
    if p.returncode!=expected:raise ValueError(name+' actual exit='+str(p.returncode)+' '+(p.stdout+p.stderr).decode(errors='replace')[-3500:])
    return p
for state in ['original','patched']:
    build=out/state
    command=['cmake','-S',str(root),'-B',str(build),'-DREVIEW_SOURCE='+str(root/state),'-DCMAKE_BUILD_TYPE=Release']
    command+=['-G','NMake Makefiles'] if windows else ['-G','Unix Makefiles']
    run(state+'-configure',command,root)
    run(state+'-build',['cmake','--build',str(build),'--config','Release','--parallel','2'],root)
    binary=build/('stream_state.exe' if windows else 'stream_state')
    result=run(state+'-run',[str(binary)]+[str(root/'fixtures'/name) for name in ['ztxt.png','itxt.png','iccp.png']],root,2 if state=='original' else 0)
    data=json.loads(result.stdout);assert data['libpngVersion']=='1.6.57' and len(data['rows'])==3
    assert data['lifecycleContractFailures']==(3 if state=='original' else 0) and all(x['pixelsVerified'] for x in data['rows'])
    assert not data['invalidInputUsed'] and not data['unsafeReadSequenceUsed']
    libraries=list(build.glob('*review_png*'))+list(build.glob('libreview_png*'))
    print('LIBPNG_BENIGN_CONTROL_OK platform='+platform.system()+' state='+state+' cases=3 lifecycle_failures='+str(data['lifecycleContractFailures']),flush=True)
print('LIBPNG_BENIGN_CONTROLS_COMPLETE',flush=True)
