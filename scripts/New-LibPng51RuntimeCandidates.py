"""Create unpublished libpng-fix candidates from actual new runtimes and retained notice packages."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import xml.etree.ElementTree as E
import zipfile


def require(value,message):
    if not value:raise ValueError(message)


def sha(raw):return hashlib.sha256(raw).hexdigest()


def row(path,raw):return dict(path=path,bytes=len(raw),sha256=sha(raw))


def encoded(value):return (json.dumps(value,indent=2)+'\n').encode()


def zip_bytes(files):
    out=io.BytesIO()
    with zipfile.ZipFile(out,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for name,raw in sorted(files.items()):
            item=zipfile.ZipInfo(name,(2000,1,1,0,0,0));item.compress_type=zipfile.ZIP_DEFLATED;item.create_system=3;item.external_attr=0o100644<<16
            z.writestr(item,raw)
    return out.getvalue()


def entries(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require(z.testzip() is None and len(z.namelist())==len(set(z.namelist())),'Input package CRC or duplicate path differs')
        require(all(not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)',n) for n in z.namelist()),'Unsafe package path')
        return {n:z.read(n) for n in z.namelist() if not n.endswith('/')}


def spdx(package,version,files,raw):
    digest=sha(raw);identifier='SPDXRef-Package'
    file_rows=[]
    for i,(name,data) in enumerate(sorted(files.items()),1):
        file_rows.append(dict(fileName='./'+name,SPDXID='SPDXRef-File-'+str(i),checksums=[dict(algorithm='SHA1',checksumValue=hashlib.sha1(data).hexdigest()),dict(algorithm='SHA256',checksumValue=sha(data))],
                              licenseConcluded='NOASSERTION',licenseInfoInFiles=['NOASSERTION'],copyrightText='NOASSERTION'))
    verification=hashlib.sha1(''.join(sorted(hashlib.sha1(b).hexdigest() for b in files.values())).encode()).hexdigest()
    return dict(spdxVersion='SPDX-2.3',dataLicense='CC0-1.0',SPDXID='SPDXRef-DOCUMENT',name=package+'-'+version,
        documentNamespace='https://github.com/guojin-yan/OpenCV-CSharp-API/spdx/libpng-candidate/'+digest,
        creationInfo=dict(creators=['Tool: OpenCV-CSharp-API-libpng-candidate-inventory'],created='2026-12-09T00:00:00Z'),
        packages=[dict(name=package,SPDXID=identifier,versionInfo=version,downloadLocation='NOASSERTION',filesAnalyzed=True,
            packageVerificationCode=dict(packageVerificationCodeValue=verification),checksums=[dict(algorithm='SHA256',checksumValue=digest)],
            licenseConcluded='NOASSERTION',licenseDeclared='NOASSERTION',copyrightText='NOASSERTION',
            sourceInfo='Unpublished local libpng-fix runtime candidate. File inventory only; complete component attribution and final release approval remain open.')],
        files=file_rows,relationships=[dict(spdxElementId='SPDXRef-DOCUMENT',relationshipType='DESCRIBES',relatedSpdxElement=identifier)]+
            [dict(spdxElementId=identifier,relationshipType='CONTAINS',relatedSpdxElement=f['SPDXID']) for f in file_rows])


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,required=True);p.add_argument('--build-output',type=Path,required=True)
    p.add_argument('--runtime-inputs',type=Path,required=True);p.add_argument('--output',type=Path,required=True);p.add_argument('--logical-root',required=True)
    a=p.parse_args();repo=a.repository_root.resolve();build_root=a.build_output.resolve();out=a.output.resolve();inputs=a.runtime_inputs.resolve()
    require(not out.exists(),'Use a fresh candidate package directory');out.mkdir(parents=True)
    logical=a.logical_root.rstrip('/');require(logical.startswith('artifacts/libpng51-default-runtime/') and '..' not in logical,'Use the task artifact namespace')
    build_raw=(build_root/'build.json').read_bytes();build=json.loads(build_raw)
    require(build['status']=='verified-local-libpng-runtime-build' and len(build['profiles'])==2 and all(v is False for v in build['limits'].values()),'Successful actual local runtime build required')
    probe=json.loads((build_root/'libpng-probe/run.json').read_bytes())
    require(probe['runExitCode']==0 and probe['probe']['lifecycleContractFailures']==0 and len(probe['probe']['rows'])==3,'Actual rebuilt libpng library must pass benign controls')
    require(sha(Path(probe['library']['path']).read_bytes())==probe['library']['sha256'],'Actual tested static library changed')
    windows=build['rid']=='win-x64';parent_record=json.loads((repo/('packaging/release/opencv-5.1.0-'+('windows' if windows else 'linux')+'-thirdparty-evidence.json')).read_bytes())
    version='5.1.0-libpng.'+build['baseCommit'][:7];rows=[]
    for profile in build['profiles']:
        name=profile['profile'];parent=next(x for x in parent_record['packages'] if x['profile']==name and (windows or x['flavor']=='preview'))
        parent_path=parent.get('path',parent.get('artifactPath'));parent_raw=(repo/parent_path).read_bytes()
        require(sha(parent_raw)==parent['sha256'] and len(parent_raw)==parent['bytes'],'Original notice package changed')
        original=entries(parent_raw);files=dict(original);expected={Path(x['path']).name:x for x in profile['files']}
        native={n:b for n,b in original.items() if n.startswith('runtimes/')}
        require({Path(n).name for n in native}==set(expected),'Rebuilt native closure must match retained package profile')
        for n in native:
            source=build_root/(name+'-runtime')/Path(n).name;data=source.read_bytes();require(len(data)==expected[source.name]['bytes'] and sha(data)==expected[source.name]['sha256'],'New native payload changed')
            files[n]=data
        provenance=(inputs/(build['rid']+'-'+name)/'runtime-input.provenance.json').read_bytes();source_provenance=json.loads(provenance)
        patches=source_provenance['OpenCvSourcePatches']
        require(len(patches)==3 and patches[1]['Cve']=='CVE-2022-1941' and patches[2]['Cve']=='CVE-2026-46675' and patches[1]['CheckOnly'] and patches[2]['CheckOnly'],'Artifact source validation must retain all three patches')
        require(len(source_provenance['OpenCvSourcePatchTools'])==3,'Artifact source tool closure differs')
        package=parent['packageId'];nuspec=next(n for n in files if n.endswith('.nuspec'));ns={'n':'http://schemas.microsoft.com/packaging/2012/06/nuspec.xsd'}
        E.register_namespace('',ns['n']);xml=E.fromstring(files[nuspec]);metadata=xml.find('n:metadata',ns)
        require(metadata.find('n:id',ns).text==package,'Retained package identity changed');metadata.find('n:version',ns).text=version
        repository=metadata.find('n:repository',ns)
        if repository is not None:repository.set('commit',build['baseCommit'])
        files[nuspec]=E.tostring(xml,encoding='utf-8',xml_declaration=True)
        for n in list(files):
            if n.endswith('.psmdcp'):
                core=E.fromstring(files[n]);core.find('{http://schemas.openxmlformats.org/package/2006/metadata/core-properties}version').text=version;files[n]=E.tostring(core,encoding='utf-8',xml_declaration=True)
        old_metadata={n:b for n,b in files.items() if n.startswith('build/') and n.endswith(('.json','.zip','.txt'))}
        for n in old_metadata:del files[n]
        files['build/pre-libpng-metadata.zip']=zip_bytes(old_metadata)
        files['build/runtime-input.provenance.json']=provenance
        evidence=dict(schemaVersion=1,candidateOnly=True,rid=build['rid'],profile=name,packageId=package,packageVersion=version,openCvVersion='5.1.0',
            baseCommit=build['baseCommit'],worktreeChangesIncluded=True,execution='local',buildReceiptSha256=sha(build_raw),actualLibPngProbeSha256=sha((build_root/'libpng-probe/run.json').read_bytes()),
            parentNoticePackage=row(parent_path,parent_raw),sourcePatches=patches,nativeFiles=[row(n,files[n]) for n in sorted(native)],
            limits=dict(publicationAllowed=False,hostedValidated=False,allRidsRemediated=False,activeSupportPromoted=False,completeComponentReview=False,finalReleaseSbomApproved=False))
        files['build/libpng-remediation.json']=encoded(evidence)
        parent_provenance=json.loads(original['build/JYPPX.OpenCV.runtime.provenance.json'])
        new_provenance=dict(SchemaVersion=1,PackageId=package,PackageVersion=version,OpenCvVersion='5.1.0',Rid=parent_provenance['Rid'],RuntimeProfile=name,
            NativeAbiVersion=1,PrimaryNativeLoaderName=parent_provenance['PrimaryNativeLoaderName'],RequiredModules=profile['modules'],OptionalModulesRequested=[],OptionalModulesStaged=[],
            SourceCommit=build['baseCommit'],WorktreeChangesIncluded=True,ParentMetadata='build/pre-libpng-metadata.zip',
            LibPngRemediation='build/libpng-remediation.json',RuntimeInputProvenance='build/runtime-input.provenance.json',OpenCvSourcePatches=patches,PublicationAllowed=False,
            RuntimeFiles=[dict(FileName=Path(n).name,ArtifactPath=n,Bytes=len(files[n]),Sha256=sha(files[n])) for n in sorted(native) if Path(n).name.startswith(('opencv_','libopencv_'))],
            NativeLoaderFiles=[dict(FileName=Path(n).name,ArtifactPath=n,Bytes=len(files[n]),Sha256=sha(files[n])) for n in sorted(native) if Path(n).name.startswith(('JYPPX.','libJYPPX.'))])
        files['build/JYPPX.OpenCV.runtime.provenance.json']=encoded(new_provenance)
        for fix in ['protobuf-cve-2022-1941','libpng-stream-detach']:
            files['licenses/patches/opencv-5.1.0-'+fix+'.patch']=(repo/('packaging/runtime/patches/opencv-5.1.0-'+fix+'.patch')).read_bytes()
        files['licenses/patches/libpng-remediation.txt']=b'Upstream libpng stream-buffer detachment fix aa77ef38c17ab2fc1b41bec09fb973c6a386641d.\nBackported to OpenCV 5.1.0 bundled libpng 1.6.57; version macro retained.\nOriginal libpng and Protobuf license texts remain in this package.\n'
        content=E.fromstring(files['[Content_Types].xml']);cns='{http://schemas.openxmlformats.org/package/2006/content-types}'
        for child in list(content):
            if child.tag==cns+'Override' and child.attrib.get('PartName','').lstrip('/') not in files:content.remove(child)
        extensions={x.attrib.get('Extension') for x in content if x.tag==cns+'Default'}
        for extension in ['patch','zip']:
            if extension not in extensions:E.SubElement(content,cns+'Default',Extension=extension,ContentType='application/octet-stream')
        files['[Content_Types].xml']=E.tostring(content,encoding='utf-8',xml_declaration=True)
        require(all(files[n]==b for n,b in original.items() if n.startswith('licenses/') or n=='THIRD_PARTY_NOTICES.txt'),'Original notice/license bytes changed')
        raw=zip_bytes(files);require(raw==zip_bytes(files),'Candidate did not regenerate deterministically')
        filename=package+'.'+version+'.nupkg';(out/filename).write_bytes(raw)
        (out/(filename+'.spdx.json')).write_bytes(encoded(spdx(package,version,files,raw)))
        rows.append(dict(**row(logical+'/packages/'+filename,raw),packageId=package,packageVersion=version,profile=name,rid=build['rid'],
            entries=[row(n,b) for n,b in sorted(files.items())],addedEntries=sorted(n for n in files if n.startswith(('build/','licenses/'))),remediation=evidence))
    managed_path='artifacts/avif-icc51/packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg';managed=(repo/managed_path).read_bytes()
    require(sha(managed)=='b72f73c76c433a1655163cbb37271bc2203be06871025e3649bd260e15b76123','Use the exact current delivered managed package')
    manifest=dict(schemaVersion=1,execution='local-libpng-runtime-rebuild',build=row(logical+'/runtime-build/build.json',build_raw),managed=row(managed_path,managed),packages=rows,publicationAllowed=False)
    (out/'packages.json').write_bytes(encoded(manifest));print('LIBPNG_RUNTIME_CANDIDATES_CREATED rid='+build['rid']+' runtime_packages=2 version='+version,flush=True)


if __name__=='__main__':main()
