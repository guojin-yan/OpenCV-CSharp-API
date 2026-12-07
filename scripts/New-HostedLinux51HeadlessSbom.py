"""Inventory original headless prereleases; this tool does not authorize publication."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import struct
from urllib.parse import quote
import xml.etree.ElementTree as ET
import zipfile

REPOSITORY = 'https://github.com/guojin-yan/OpenCV-CSharp-API'
IDENTITIES = {
    'JYPPX.OpenCV.runtime.linux-x64.preview': 'full',
    'JYPPX.OpenCV.runtime.linux-x64.preview.mini': 'mini',
}
MODULES = {
    'full': ['core','imgcodecs','imgproc','videoio','flann','geometry','calib','stereo',
             'dnn','ml','objdetect','photo','features','video','stitching','ptcloud'],
    'mini': ['core','imgproc','imgcodecs','videoio','geometry','flann'],
}


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def generate(package, source_commit, created):
    require(re.fullmatch('[a-f0-9]{40}',source_commit), 'Full executed source commit required')
    instant = datetime.fromisoformat(created.replace('Z','+00:00'))
    require(instant.tzinfo is not None and instant.utcoffset().total_seconds() == 0, 'UTC creation time required')
    created = instant.astimezone(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    raw = package.read_bytes()
    with zipfile.ZipFile(package) as archive:
        names = archive.namelist()
        require(archive.testzip() is None and len(names) == len({n.casefold() for n in names}), 'Corrupt/duplicate candidate archive')
        require(all(n and not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)',n) for n in names), 'Unsafe candidate entry')
        require(all(e.date_time == (1980,1,1,0,0,0) for e in archive.infolist()), 'Original headless candidate ZIP normalization differs')
        files = {e.filename:archive.read(e) for e in archive.infolist() if not e.is_dir()}
    specifications = [ET.fromstring(b) for n,b in files.items() if n.endswith('.nuspec')]
    require(len(specifications) == 1, 'One original nuspec required')
    nodes = {n.tag.rsplit('}',1)[-1]:n for n in specifications[0].iter()}
    identity,version = nodes['id'].text,nodes['version'].text
    require(identity in IDENTITIES and version == '5.1.0-headless.'+source_commit[:7]
            and package.name == identity+'.'+version+'.nupkg', 'Only the exact same-source headless candidate is supported')
    require(nodes['repository'].attrib == dict(type='git',url=REPOSITORY,commit=source_commit), 'Candidate repository source differs')
    require(nodes['license'].text == 'Apache-2.0' and nodes['license'].attrib == {'type':'expression'}, 'Candidate license declaration differs')
    profile = IDENTITIES[identity]
    provenance = json.loads(files['build/headless-candidate.json'])
    require(provenance['profile'] == profile and provenance['sourceBaseCommit'] == source_commit
            and provenance['openCvVersion'] == '5.1.0' and provenance['publicationAllowed'] is False
            and provenance['activeIdentityAdded'] is False and provenance['modules'] == MODULES[profile]
            and provenance['omittedModules'] == ['highgui'], 'Candidate profile/promotion boundary differs')
    native = {Path(n).name:b for n,b in files.items() if n.startswith('runtimes/linux-x64/native/')}
    expected = {'libJYPPX.OpenCV.Native.so'} | {'libopencv_'+m+'.so'+suffix for m in MODULES[profile] for suffix in ['', '.501', '.5.1.0']}
    require(set(native) == expected, 'Headless module/alias closure differs')
    require(all(len(b) >= 64 and b[:6] == b'\x7fELF\x02\x01' and struct.unpack_from('<HH',b,16) == (3,62) for b in native.values()),
            'Native x64 shared objects required')
    native_rows = [dict(path=n,bytes=len(b),sha256=sha(b)) for n,b in sorted(native.items())]
    require(native_rows == provenance['nativeFiles'], 'Native bytes differ from original candidate provenance')
    file_rows,sha1s = [],[]
    for name,content in sorted(files.items()):
        digest = hashlib.sha1(content).hexdigest();sha1s.append(digest)
        file_rows.append(dict(SPDXID='SPDXRef-File-'+sha(name.encode())[:24],fileName='./'+name,
                              checksums=[dict(algorithm='SHA1',checksumValue=digest),dict(algorithm='SHA256',checksumValue=sha(content))],
                              licenseConcluded='NOASSERTION',licenseInfoInFiles=['NOASSERTION'],copyrightText='NOASSERTION'))
    require(len({r['SPDXID'] for r in file_rows}) == len(file_rows), 'File identifier collision')
    verification = hashlib.sha1(''.join(sorted(sha1s)).encode()).hexdigest()
    main = dict(SPDXID='SPDXRef-Package',name=identity,versionInfo=version,packageFileName=package.name,
                downloadLocation='NOASSERTION',filesAnalyzed=True,licenseConcluded='NOASSERTION',
                licenseDeclared='Apache-2.0',copyrightText='NOASSERTION',
                checksums=[dict(algorithm='SHA256',checksumValue=sha(raw))],
                packageVerificationCode=dict(packageVerificationCodeValue=verification),
                sourceInfo=REPOSITORY+' commit '+source_commit+'; original headless '+profile+
                           ' candidate, OpenCV 5.1.0; selected modules: '+','.join(MODULES[profile]),
                comment='Candidate file inventory only. Complete third-party/transitive review, final release SBOM, signing, support promotion and publication remain unapproved.',
                externalRefs=[dict(referenceCategory='PACKAGE-MANAGER',referenceType='purl',
                                   referenceLocator='pkg:nuget/'+identity+'@'+version)])
    opencv = dict(SPDXID='SPDXRef-OpenCV',name='OpenCV',versionInfo='5.1.0',
                  downloadLocation='https://github.com/opencv/opencv/archive/refs/tags/5.1.0.tar.gz',
                  filesAnalyzed=False,licenseConcluded='NOASSERTION',licenseDeclared='Apache-2.0',
                  copyrightText='NOASSERTION',sourceInfo='Official 5.1.0 source with the reviewed repository patches; static transitive inventory remains incomplete.')
    document = dict(spdxVersion='SPDX-2.3',dataLicense='CC0-1.0',SPDXID='SPDXRef-DOCUMENT',
                    name=identity+'-'+version+'-candidate-sbom',
                    documentNamespace=REPOSITORY+'/sbom/headless-candidate/'+quote(identity,safe='')+'/'+version+'/'+sha(raw),
                    creationInfo=dict(created=created,creators=['Tool: OpenCV-CSharp-API headless candidate SPDX generator','Organization: JYPPX']),
                    packages=[main,opencv],files=file_rows,
                    relationships=[dict(spdxElementId='SPDXRef-DOCUMENT',relationshipType='DESCRIBES',relatedSpdxElement='SPDXRef-Package'),
                                   dict(spdxElementId='SPDXRef-Package',relationshipType='DEPENDS_ON',relatedSpdxElement='SPDXRef-OpenCV')]+
                                  [dict(spdxElementId='SPDXRef-Package',relationshipType='CONTAINS',relatedSpdxElement=r['SPDXID']) for r in file_rows])
    return (json.dumps(document,indent=2)+'\n').encode()


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--package',type=Path,required=True)
    p.add_argument('--source-commit',required=True)
    p.add_argument('--created',required=True)
    p.add_argument('--output',type=Path,required=True)
    p.add_argument('--check',action='store_true')
    a = p.parse_args();raw = generate(a.package,a.source_commit,a.created)
    if a.check:
        require(a.output.read_bytes() == raw, 'Candidate SPDX regeneration differs')
    else:
        require(not a.output.exists(), 'Preserve previous candidate SPDX output')
        a.output.parent.mkdir(parents=True,exist_ok=True);a.output.write_bytes(raw)
    print('HOSTED_HEADLESS_51_CANDIDATE_SPDX_OK sha256='+sha(raw)+' publication_allowed=false mode='+('check' if a.check else 'write'))


if __name__ == '__main__':
    main()
