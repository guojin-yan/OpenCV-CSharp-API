"""Exercise Linux security workflow boundaries and rehashed snapshot tampering."""
import argparse
import copy
import io
import json
import re
import struct
import tarfile
import tempfile
from pathlib import Path
import Linux51Security as s
import HostedLinux51Security as hosted


def workflow(text):
    s.require(re.search(r'^on:\n  workflow_dispatch:\n', text, re.M) and
              not re.search(r'(?m)^  (?:push|pull_request|workflow_call|workflow_run|schedule):|(?i:contents|packages|id-token):\s*write|nuget\s+push|gh\s+release|^\s+(?:run-id|github-token):', text), 'Manual read-only workflow required')
    jobs = re.split(r'(?m)(?=^  (?:validate|produce|consume):$)', text)
    s.require(len(jobs) == 4 and all(re.search(r'(?m)^    runs-on: ubuntu-24\.04$', j) and 'fetch-depth: 0' in j for j in jobs[1:]), 'Native x64/fresh checkout required')
    s.require('Initialize-UpstreamMapSourceEvidence.ps1' in jobs[1] and 'Test-ProjectInvariants.ps1' in jobs[1]
              and jobs[1].index('Initialize-UpstreamMapSourceEvidence.ps1') < jobs[1].index('Test-ProjectInvariants.ps1'), 'Full current invariant validation required')
    s.require('host-produce' in jobs[2] and 'if: always()' in jobs[2] and not re.search(r'(?m)^    needs:', jobs[2])
              and "if: github.repository == 'guojin-yan/OpenCV-CSharp-API'" in jobs[2], 'Native security producer/failure artifacts required')
    s.require('needs: [validate, produce]' in jobs[3] and 'distro: [ubuntu, debian, fedora]' in jobs[3]
              and 'fail-fast: false' in jobs[3] and 'host-consume' in jobs[3] and 'if: always()' in jobs[3]
              and 'name: linux-51-security-producer-x64' in jobs[3] and '--input "$RUNNER_TEMP/linux-security-input"' in jobs[3], 'Same-run fresh three-distro consumers required')


def initialization(text):
    trust = '\ngit config --global --add safe.directory "$security_repo"\n'
    s.require(trust in text and text.count('safe.directory') == 1
              and text.index(trust) < text.index('python3 "$security_repo/scripts/HostedLinux51Security.py" install'), 'Trust only the mounted checkout for producer and consumer Git operations')
    for manager in ['apt-get', 'dnf']:
        install = next(line for line in text.splitlines() if manager in line and 'install ' in line and 'python3' in line)
        s.require(' git ' in install, 'Historical source verification requires Git in every consumer distribution')


def fixture_elf(kind=1, sections=False):
    data = bytearray(64)
    data[:7] = b'\x7fELF\x02\x01\x01'
    struct.pack_into('<HHI', data, 16, kind, 62, 1)
    if sections:
        strings = b'\0.shstrtab\0.text\0.rodata\0.data\0'
        chunks = [b'', strings, b'instructions', b'constants', b'variables']
        rows = [(0,)*10]
        for index, (name, chunk) in enumerate(zip(['.shstrtab', '.text', '.rodata', '.data'], chunks[1:]), 1):
            offset = len(data); data.extend(chunk)
            rows.append((strings.index(name.encode()), 3 if index == 1 else 1, 0, 0, offset, len(chunk), 0, 0, 1, 0))
        struct.pack_into('<Q', data, 40, len(data))
        struct.pack_into('<HHH', data, 58, 64, len(rows), 1)
        for r in rows:data.extend(struct.pack('<IIQQQQIIQQ', *r))
    return bytes(data)


def fixture(repo):
    # Synthetic ELF objects exercise parsing only; these fixtures never claim a build or execution.
    obj = fixture_elf()
    names = ['wire.o', 'ext.o', 'lite.o']+[f'other{i}.o' for i in range(39)]
    archive = b'!<arch>\n'
    for name in names:
        header = f'{name+"/":<16}{0:<12}{0:<6}{0:<6}{100644:<8}{len(obj):<10}`\n'.encode()
        s.require(len(header) == 60, 'Synthetic ar fixture header drift')
        archive += header+obj+(b'\n' if len(obj)%2 else b'')
    files = {'library/liblibprotobuf.a':archive, 'probe/probe':fixture_elf(3), 'probe/probe.stderr.log':b'',
             'dnn/built.so':fixture_elf(3, True), 'dnn/installed.so':fixture_elf(3, True)}
    review = s.unzip((repo/'packaging/release/opencv-5.1.0-protobuf-security/source-review.zip').read_bytes())
    for name in s.FIXED:files['source/'+name] = review['fixed-control/3rdparty/protobuf/src/google/protobuf/'+name]
    for p in s.TOOLS:files['executed/'+p] = (repo/p).read_bytes()
    result = s.read(repo/'packaging/release/opencv-5.1.0-protobuf-security/linux-fixed-control/probe.stdout.json')
    probe = dict(expected='fixed', compileExitCode=0, probeExitCode=0, timeoutSeconds=15, addressSpaceLimitBytes=512*1024**2,
                 probe=result, binary=s.row(files['probe/probe'], '/probe'), library=s.row(archive, '/library'))
    files['probe/probe.stdout.json'] = (json.dumps(result)+'\n').encode()
    files['probe/run.json'] = json.dumps(probe).encode()
    compiles = []
    files['tracking/protobuf.commands.log'] = b'compile wire_format.cc\ncompile extension_set.cc\ncompile wire_format_lite.cc\n'
    files['tracking/dnn.commands.log'] = b'c++ -shared dnn.o 3rdparty/lib/liblibprotobuf.a -o libopencv_dnn.so\n'
    for name, member, headers in [('wire_format.cc',names[0],[]), ('extension_set.cc',names[1],['extension_set_inl.h']), ('wire_format_lite.cc',names[2],['wire_format_lite.h'])]:
        path='objects/'+member; dep='tracking/'+name+'.deps.log'
        files[path]=obj; files[dep]=(f'/source/{name} /build/{member} '+' '.join(headers)).encode()
        compiles.append(dict(sourcePath='/source/'+name, objectMember=member, objectPath=path, dependenciesPath=dep,
                             objectBuildPath='/build/'+member, fixedHeaders=headers, command='compile '+name))
    build=dict(schemaVersion=1,status='verified-hosted-linux-x64-security-build',limits=copy.deepcopy(s.LIMITS),sourceInputs=s.source_rows(repo),
               fixedSourceCompiles=compiles, libraryBuildPath='/build/3rdparty/lib/liblibprotobuf.a', libraryRelativePath='3rdparty/lib/liblibprotobuf.a',
               installedDnnSha256=s.sha(files['dnn/installed.so']))
    return build, files


def rehash(build, files):
    data = s.zip_bytes(files)
    build['archive'] = s.row(data,'security/inputs.zip')
    build['files'] = [s.row(b,p) for p,b in sorted(files.items())]
    return data


def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--repository-root',type=Path,default=Path(__file__).resolve().parents[1]);a=parser.parse_args();repo=a.repository_root.resolve()
    contract=s.read(repo/s.CONTRACT);s.validate_contract(contract)
    text=(repo/s.WORKFLOW).read_text(encoding='utf-8-sig').replace('\r\n','\n');workflow(text)
    shell=(repo/'scripts/Initialize-HostedLinux51Security.sh').read_text(encoding='utf-8-sig').replace('\r\n','\n');initialization(shell)
    rejected=0
    def reject(action):
        nonlocal rejected
        try:action()
        except ValueError:rejected+=1
        else:raise ValueError('Invalid workflow/security snapshot accepted')
    s.require(hosted.package_arguments(repo) == ['-OpenCvVersion','5.1.0','-PackageRevision','0','-PackageVersion','5.1.0.0'], 'Actual package parser must preserve four-part input and normalized 5.1.0 identity')
    for version in ['5.1.0','5.0.0.0']:
        reject(lambda version=version:hosted.package_arguments(repo,version))
    with tempfile.TemporaryDirectory(prefix='opencv-linux-security-tar-') as tmp:
        root=Path(tmp);archive=root/'verified.tar.gz';raw=b'actual system tar extraction fixture\n'
        with tarfile.open(archive,'w:gz') as z:
            entry=tarfile.TarInfo('toolchain/fixture.txt');entry.size=len(raw);z.addfile(entry,io.BytesIO(raw))
        digest=s.sha(archive.read_bytes())
        s.require(hosted.extract_verified_toolchain(archive,root/'accepted','sha256',digest)==digest
                  and (root/'accepted/toolchain/fixture.txt').read_bytes()==raw, 'Actual verified system tar extraction differs')
        reject(lambda:hosted.extract_verified_toolchain(archive,root/'rejected','sha256','0'*64))
        s.require(not (root/'rejected').exists(), 'Digest rejection must precede extraction/output creation')
    for changed in [shell.replace('git config --global --add safe.directory "$security_repo"','true'),
                    shell.replace('git config --global --add safe.directory "$security_repo"','git config --global --add safe.directory "*"')]:
        reject(lambda changed=changed:initialization(changed))
    for manager in ['apt-get', 'dnf']:
        install = next(line for line in shell.splitlines() if manager in line and 'install ' in line and 'python3' in line)
        reject(lambda install=install:initialization(shell.replace(install, install.replace(' git ', ' '))))
    for before,after in [('contents: read','contents: write'),('  workflow_dispatch:','  push:\n  workflow_dispatch:'),
                         ('ubuntu-24.04','ubuntu-24.04-arm'),('Test-ProjectInvariants.ps1','Test-SmallSubset.ps1'),
                         ('host-produce','skip-produce'),('host-consume','skip-consume'),('if: always()','if: success()'),
                         ('needs: [validate, produce]','needs: produce'),('distro: [ubuntu, debian, fedora]','distro: [ubuntu]'),
                         ('name: linux-51-security-producer-x64','name: unrelated'),
                         ('--input "$RUNNER_TEMP/linux-security-input"','--input "/old"')]:
        reject(lambda before=before,after=after:workflow(text.replace(before,after)))
    for key,value in [('architecture','arm64'),('opencvCommit','0'*40),('separateMinimalUpstreamBuild',True),('sdkSha512','0'*128),
                      ('producerImage','ubuntu:latest'),('frameworks',{'net10.0':'10.0.15'})]+[(k,True) for k in s.LIMITS]:
        altered=copy.deepcopy(contract);altered[key]=value;reject(lambda altered=altered:s.validate_contract(altered))
    build,files=fixture(repo);data=rehash(build,files);s.validate_snapshot(build,data,repo)
    for kind in ['old-source','foreign-object','foreign-probe','object-substitution','missing-compiler-dependency','missing-header','missing-command','missing-link-input','installed-code-change','probe-failure','tool-source','publication']:
        b=copy.deepcopy(build);f=copy.deepcopy(files)
        if kind=='old-source':f['source/wire_format.cc']=b'original vulnerable source'
        elif kind=='foreign-object':
            raw=bytearray(f['library/liblibprotobuf.a']);struct.pack_into('<H',raw,8+60+18,183);f['library/liblibprotobuf.a']=bytes(raw)
        elif kind=='foreign-probe':
            raw=bytearray(f['probe/probe']);struct.pack_into('<H',raw,18,183);f['probe/probe']=bytes(raw)
            probe=json.loads(f['probe/run.json']);probe['binary']=s.row(bytes(raw),'/probe');f['probe/run.json']=json.dumps(probe).encode()
        elif kind=='object-substitution':f[b['fixedSourceCompiles'][0]['objectPath']]+=b'changed'
        elif kind=='missing-compiler-dependency':f[b['fixedSourceCompiles'][0]['dependenciesPath']]=b'wrong source'
        elif kind=='missing-header':f[b['fixedSourceCompiles'][1]['dependenciesPath']]=b'/source/extension_set.cc /build/ext.o'
        elif kind=='missing-command':f['tracking/protobuf.commands.log']=b'not compiled'
        elif kind=='missing-link-input':f['tracking/dnn.commands.log']=b'c++ -shared dnn.o -o libopencv_dnn.so'
        elif kind=='installed-code-change':
            raw=f['dnn/installed.so'].replace(b'instructions',b'changed-code');f['dnn/installed.so']=raw;b['installedDnnSha256']=s.sha(raw)
        elif kind=='probe-failure':
            probe=json.loads(f['probe/run.json']);probe['probeExitCode']=2;f['probe/run.json']=json.dumps(probe).encode()
        elif kind=='tool-source':f['executed/scripts/HostedLinux51Security.py']+=b'changed'
        else:b['limits']['publicationAllowed']=True
        altered=rehash(b,f);reject(lambda b=b,altered=altered:s.validate_snapshot(b,altered,repo))
    reject(lambda:s.unzip(s.zip_bytes({'../outside':b'no'})))
    print(f'HOSTED_LINUX_51_SECURITY_WORKFLOW_OK architecture=x64 profiles=2 consumers=3 synthetic_snapshot_only=true negatives={rejected} publication=false')


if __name__=='__main__':main()
