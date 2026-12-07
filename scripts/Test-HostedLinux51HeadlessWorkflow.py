"""Reject false headless package, GUI recovery and hosted execution boundaries."""
import argparse
import copy
import json
from pathlib import Path
import struct
import tempfile

import HostedLinux51Headless as h


def workflow(text):
    h.s.require(text.count('workflow_dispatch:') == 1 and 'contents: read' in text
                and text.count('runs-on: ubuntu-24.04') == 3
                and 'needs: [validate, produce]' in text
                and 'distro: [ubuntu22, ubuntu24, debian12]' in text
                and 'fail-fast: false' in text, 'Three native distro consumers and aggregate dependency required')
    for token in ['scripts/Initialize-UpstreamMapSourceEvidence.ps1', 'scripts/Test-ProjectInvariants.ps1',
                  'HostedLinux51Headless.py host-produce', 'HostedLinux51Headless.py host-consume',
                  '--input "$RUNNER_TEMP/headless-input"', 'actions/download-artifact@',
                  'name: headless-51-producer-x64', 'if-no-files-found: error']:
        h.s.require(token in text, 'Required headless workflow boundary missing: '+token)
    h.s.require(text.count('if: always()') == 2 and text.count('actions/setup-dotnet@') == 2
                and all(token not in text for token in ['pull_request_target:', 'contents: write', 'dotnet nuget push', 'gh release create']),
                'Manual read-only non-publishing workflow with retained failures required')


def fixture(repo, profile, context):
    matrix = h.s.read(repo/'packaging/runtime/runtime-generic-linux-preview-matrix.json')
    modules, = [r['modules'] for r in matrix['profiles'] if r['name'] == profile]
    modules = [m for m in modules if m != 'highgui']
    raw = bytearray(64); raw[:6] = b'\x7fELF\x02\x01'; struct.pack_into('<HH', raw, 16, 3, 62)
    names = {'libJYPPX.OpenCV.Native.so'} | {'libopencv_'+m+'.so'+suffix for m in modules for suffix in ['', '.501', '.5.1.0']}
    native = {n:bytes(raw) for n in sorted(names)}
    identity = 'JYPPX.OpenCV.runtime.linux-x64.preview'+('.mini' if profile == 'mini' else '')
    version = '5.1.0-headless.'+context['sourceCommit'][:7]
    spec = '<package><metadata><id>'+identity+'</id><version>'+version+'</version><repository type="git" url="https://github.com/guojin-yan/OpenCV-CSharp-API" commit="'+context['sourceCommit']+'"/></metadata></package>'
    provenance = dict(sourceBaseCommit=context['sourceCommit'], publicationAllowed=False, activeIdentityAdded=False,
                      omittedModules=['highgui'], profile=profile, modules=modules,
                      nativeFiles=[h.s.row(b,n) for n,b in native.items()],
                      abi=dict(generatedIndependently=True, exportCount=2669 if profile == 'full' else 527))
    files = {'fixture.nuspec':spec.encode(), 'build/headless-candidate.json':json.dumps(provenance).encode()}
    files.update({'runtimes/linux-x64/native/'+n:b for n,b in native.items()})
    result = dict(status='passed', profile=profile, openCvVersion='5.1.0', targetFramework='net10.0', runtimeVersion='10.0.15',
                  nativeFiles=[dict(name=n,bytes=len(b),sha256=h.s.sha(b)) for n,b in native.items()],
                  highgui=dict(status='passed', checks=[dict(name=n, nativeRecovery=True, status='NOT_LINKED' if profile == 'full' else 'entrypoint-absent')
                      for n in ['NamedWindow','DestroyWindow','ImShow','CreateTrackbar','GetCurrentUIFramework','WaitKey']]),
                  image=dict(exactPixelRoundtrip=True), video=dict(frameCount=3,endOfFileVerified=True),
                  missingVideo=dict(status='returned-false',attempts=2,tasksBefore=1,tasksAfter=1,socketsBefore=0,socketsAfter=0,fileHandleLeaked=False),
                  dnn=dict(status='passed' if profile == 'full' else 'omitted',inferenceExecuted=profile == 'full'))
    return files, native, result


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--repository-root',type=Path,required=True)
    repo = p.parse_args().repository_root.resolve()
    raw = (repo/h.WORKFLOW).read_text(encoding='utf-8-sig')
    workflow(raw)
    count = 0
    def reject(function, *args):
        nonlocal count
        try:
            function(*args)
        except (ValueError, KeyError, IndexError, struct.error):
            count += 1
        else:
            raise AssertionError('Invalid headless boundary accepted: '+function.__name__)
    for before,after in [('needs: [validate, produce]','needs: [produce]'),
                         ('distro: [ubuntu22, ubuntu24, debian12]','distro: [ubuntu22]'),
                         ('fail-fast: false','fail-fast: true'),('contents: read','contents: write'),
                         ('HostedLinux51Headless.py host-produce','echo produce'),
                         ('HostedLinux51Headless.py host-consume','echo consume'),
                         ('scripts/Test-ProjectInvariants.ps1','echo guards'),('if: always()','if: success()'),
                         ('actions/download-artifact@','actions/checkout@'),('if-no-files-found: error','if-no-files-found: ignore')]:
        h.s.require(before in raw, 'Mutation anchor drifted')
        reject(workflow, raw.replace(before,after))
    h.render_builder(repo); program = h.render_consumer(repo)
    h.s.require(program.count(b'File.WriteAllBytes(Path.Combine(output, "pixels.png"), png);') == 1
                and b'.Where(path => Path.GetFileName(path).StartsWith("libopencv_"' in program,
                'Actual derived consumer must retain PNG and distinguish CLR from OpenCV files')
    context = dict(sourceCommit='1'*40,runId='123')
    with tempfile.TemporaryDirectory(prefix='headless-workflow-') as directory:
        path = Path(directory)/'fixture.nupkg'
        for profile in ['full','mini']:
            files,native,result = fixture(repo,profile,context)
            path.write_bytes(h.s.zip_bytes(files))
            h.package_inventory(path,profile,context)
            h.validate_result(result,profile,'net10.0','10.0.15',native)
            for field,value in [('sourceBaseCommit','0'*40),('publicationAllowed',True),('activeIdentityAdded',True),
                                ('profile','mini' if profile=='full' else 'full'),('omittedModules',[])]:
                changed=dict(files);provenance=json.loads(changed['build/headless-candidate.json']);provenance[field]=value
                changed['build/headless-candidate.json']=json.dumps(provenance).encode()
                path.write_bytes(h.s.zip_bytes(changed));reject(h.package_inventory,path,profile,context)
            for name in ['libJYPPX.OpenCV.Native.so', 'libopencv_core.so']:
                changed=dict(files);data=bytearray(changed['runtimes/linux-x64/native/'+name])
                struct.pack_into('<H',data,18,183);changed['runtimes/linux-x64/native/'+name]=bytes(data)
                path.write_bytes(h.s.zip_bytes(changed));reject(h.package_inventory,path,profile,context)
            changed=dict(files);del changed['runtimes/linux-x64/native/libopencv_core.so.501']
            path.write_bytes(h.s.zip_bytes(changed));reject(h.package_inventory,path,profile,context)
            for field,value in [('runtimeVersion','10.0.12'),('targetFramework','net8.0'),('status','skipped')]:
                changed=copy.deepcopy(result);changed[field]=value
                reject(h.validate_result,changed,profile,'net10.0','10.0.15',native)
            changes=[lambda v:v['highgui']['checks'][0].update(nativeRecovery=False),
                     lambda v:v['highgui']['checks'][0].update(status='available'),
                     lambda v:v['image'].update(exactPixelRoundtrip=False),
                     lambda v:v['video'].update(frameCount=2),
                     lambda v:v['video'].update(endOfFileVerified=False),
                     lambda v:v['missingVideo'].update(tasksAfter=2),
                     lambda v:v['missingVideo'].update(socketsAfter=1),
                     lambda v:v['missingVideo'].update(fileHandleLeaked=True),
                     lambda v:v['dnn'].update(inferenceExecuted=profile!='full')]
            for change in changes:
                value=copy.deepcopy(result);change(value)
                reject(h.validate_result,value,profile,'net10.0','10.0.15',native)
    h.s.require(all(v is False for v in h.LIMITS.values()), 'Candidate workflow cannot promote support or publication')
    print('HOSTED_HEADLESS_51_WORKFLOW_OK semantic_rejections='+str(count)+' actual_build_required=true')


if __name__ == '__main__':
    main()
