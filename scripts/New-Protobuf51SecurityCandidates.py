"""Package independently rebuilt runtimes with retained notices and explicit security provenance."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET
import zipfile


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_archive(path):
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(archive.testzip() is None and len(names) == len(set(names)), "Invalid input ZIP")
        require(all(not re.search(r"[:\\]|(?:^|/)\.\.(?:/|$)", n) and not n.startswith("/") for n in names), "Unsafe input path")
        require(not any(n.lower() == ".signature.p7s" for n in names), "Signed input cannot be repackaged")
        return {n: archive.read(n) for n in names if not n.endswith("/")}


def zip_bytes(entries):
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for name, data in sorted(entries.items()):
            item = zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0))
            item.compress_type = zipfile.ZIP_DEFLATED
            item.create_system = 3
            item.external_attr = 0o100644 << 16
            archive.writestr(item, data, compresslevel=9)
    return output.getvalue()


def json_bytes(value):
    return (json.dumps(value, indent=2) + "\n").encode()


def file_row(path, name):
    data = path.read_bytes()
    return {"path": name, "bytes": len(data), "sha256": sha(data)}


def entry_rows(entries):
    return [{"path": p, "bytes": len(data), "sha256": sha(data)} for p, data in sorted(entries.items())]


def make_package(repo, parent, build, build_bytes, profile, runtime, version):
    path = parent.get("path", parent.get("artifactPath"))
    original = read_archive(repo / path)
    parent_bytes = (repo / path).read_bytes()
    require(sha(parent_bytes) == parent["sha256"] and len(parent_bytes) == parent["bytes"], "Parent notice package binding differs")
    native = {p: data for p, data in original.items() if p.startswith("runtimes/")}
    expected = {Path(row["path"]).name: row for row in profile["files"]}
    require({Path(p).name for p in native} == set(expected), "Rebuilt runtime file closure differs from package profile")
    entries = dict(original)
    for name in native:
        source = runtime / Path(name).name
        data = source.read_bytes()
        row = expected[source.name]
        require(sha(data) == row["sha256"] and len(data) == row["bytes"], "Rebuilt runtime file drift")
        entries[name] = data
    package_id = parent["packageId"]
    nuspec = next(n for n in entries if n.endswith(".nuspec"))
    ns = {"n": "http://schemas.microsoft.com/packaging/2012/06/nuspec.xsd"}
    ET.register_namespace("", ns["n"])
    xml = ET.fromstring(entries[nuspec])
    require(xml.find("n:metadata/n:id", ns).text == package_id, "Parent package identity differs")
    xml.find("n:metadata/n:version", ns).text = version
    for name in ("repository",):
        node = xml.find("n:metadata/n:" + name, ns)
        if node is not None:
            node.set("commit", build["baseCommit"])
    entries[nuspec] = ET.tostring(xml, encoding="utf-8", xml_declaration=True)
    for name in entries:
        if name.endswith(".psmdcp"):
            core = ET.fromstring(entries[name])
            core.find("{http://schemas.openxmlformats.org/package/2006/metadata/core-properties}version").text = version
            entries[name] = ET.tostring(core, encoding="utf-8", xml_declaration=True)
    provenance_name = "build/JYPPX.OpenCV.runtime.provenance.json"
    old_provenance = json.loads(entries[provenance_name])
    history_names = [p for p in entries if p.startswith("build/") and ("provenance" in p or "supplement" in p)]
    entries["build/pre-security-metadata.zip"] = zip_bytes({p: entries[p] for p in history_names})
    for name in history_names:
        del entries[name]
    evidence = {"schemaVersion": 1, "candidateOnly": True, "rid": old_provenance["Rid"], "profile": profile["profile"],
                "packageId": package_id, "packageVersion": version, "openCvVersion": "5.1.0",
                "baseCommit": build["baseCommit"], "worktreeChangesIncluded": True, "execution": "local",
                "nativeBytesChanged": True, "parentNoticePackage": {"path": path, "bytes": len(parent_bytes), "sha256": sha(parent_bytes)},
                "parentMetadata": "build/pre-security-metadata.zip", "buildReceiptSha256": sha(build_bytes),
                "sourcePatch": build["sourcePatches"][0], "compiledProtobufLibrary": build["compiledProtobufLibrary"],
                "upstreamBuildProfile": "full", "separateMinimalUpstreamBuild": False,
                "fixedProbeCases": 18, "nativeFiles": entry_rows({p: entries[p] for p in native}),
                "limits": {"publicationAllowed": False, "hostedValidated": False, "activeIdentityPromoted": False,
                           "completeVulnerabilityReview": False, "originalCandidatesRemediated": False, "packageConsumersValidated": False}}
    entries["build/security-remediation.json"] = json_bytes(evidence)
    patch_path = "packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch"
    patch = (repo / patch_path).read_bytes()
    require(sha(patch) == evidence["sourcePatch"]["Sha256"], "Reviewed production patch differs")
    entries["licenses/patches/protobuf-cve-2022-1941.patch"] = patch
    entries["licenses/patches/README.txt"] = (
        "Protobuf 3.19.1 MessageSet fix for CVE-2022-1941.\n"
        "Backported without version-number changes from protocolbuffers/protobuf commit\n"
        "0299c03005fbfe086d8394fb7a873a8a21fe327f (included in 3.19.5).\n"
        "The existing BSD-3-Clause Protobuf license and source notices apply.\n"
        "This candidate is rebuilt locally; complete component/license/vulnerability\n"
        "review, hosted execution and final publication approval remain pending.\n").encode()
    provenance = {"SchemaVersion": 1, "PackageId": package_id, "PackageVersion": version.replace("5.1.0-", "5.1.0.0-"),
                  "OpenCvVersion": "5.1.0", "OpenCvRid": build["rid"], "Rid": old_provenance["Rid"],
                  "RuntimeProfile": profile["profile"], "SyntheticRuntimeInputs": False,
                  "PrimaryNativeLoaderName": old_provenance["PrimaryNativeLoaderName"], "RequiredModules": profile["modules"],
                  "OptionalModulesRequested": [], "OptionalModulesStaged": [],
                  "RuntimeFiles": [{"FileName": Path(p).name, "ArtifactPath": p, "Bytes": len(entries[p]), "Sha256": sha(entries[p])} for p in sorted(native)],
                  "SecurityRemediation": "build/security-remediation.json", "ParentMetadata": "build/pre-security-metadata.zip",
                  "OpenCvSourcePatches": build["sourcePatches"], "PublicationAllowed": False}
    entries[provenance_name] = json_bytes(provenance)
    content = ET.fromstring(entries["[Content_Types].xml"])
    cns = "{http://schemas.openxmlformats.org/package/2006/content-types}"
    for child in list(content):
        if child.tag == cns + "Override" and child.attrib.get("PartName", "").lstrip("/") in history_names:
            content.remove(child)
    require(all(child.tag != cns + "Override" or child.attrib.get("PartName", "").lstrip("/") in entries for child in content), "Content type references removed parent metadata")
    extensions = {c.attrib.get("Extension") for c in content if c.tag == cns + "Default"}
    for extension in ("patch", "zip"):
        if extension not in extensions:
            ET.SubElement(content, cns + "Default", Extension=extension, ContentType="application/octet-stream")
    entries["[Content_Types].xml"] = ET.tostring(content, encoding="utf-8", xml_declaration=True)
    for name in original:
        if name.startswith("licenses/") or name == "THIRD_PARTY_NOTICES.txt":
            require(entries[name] == original[name], "Parent license or notice bytes changed")
    return entries, evidence


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--build-output", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--managed-package", type=Path)
    args = parser.parse_args()
    repo, output, build_root = args.repository_root.resolve(), args.output.resolve(), args.build_output.resolve()
    require(not output.exists(), "A fresh package directory is required")
    build_bytes = (build_root / "build.json").read_bytes()
    build = json.loads(build_bytes)
    require(build["status"] == "verified-local-security-rebuild" and build["openCvVersion"] == "5.1.0" and build["execution"] == "local"
            and len(build["sourcePatches"][0]["Targets"]) == 3 and len(build["profiles"]) == 2, "Successful build receipt required")
    probe = json.loads((build_root / "protobuf-probe/run.json").read_bytes())
    require(probe["expected"] == "fixed" and probe["probeExitCode"] == 0 and probe["probe"]["fixedBehaviorFailures"] == 0
            and len(probe["probe"]["rows"]) == 18 and probe["library"]["sha256"] == build["compiledProtobufLibrary"]["sha256"], "Actual rebuilt library must pass the probe")
    windows = build["rid"] == "win-x64"
    parent_path = "packaging/release/opencv-5.1.0-" + ("windows" if windows else "linux") + "-thirdparty-evidence.json"
    parents = json.loads((repo / parent_path).read_bytes())
    version = "5.1.0-security." + build["baseCommit"][:7]
    output.mkdir(parents=True)
    packages = []
    for profile in build["profiles"]:
        parent = next(p for p in parents["packages"] if p["profile"] == profile["profile"] and (windows or p["flavor"] == "preview"))
        entries, evidence = make_package(repo, parent, build, build_bytes, profile, build_root / (profile["profile"] + "-runtime"), version)
        name = parent["packageId"] + "." + version + ".nupkg"
        data = zip_bytes(entries)
        require(data == zip_bytes(entries), "Package bytes did not regenerate identically")
        path = output / name
        path.write_bytes(data)
        packages.append({**file_row(path, path.relative_to(repo).as_posix()), "packageId": parent["packageId"], "packageVersion": version,
                         "profile": profile["profile"], "rid": evidence["rid"], "entries": entry_rows(entries),
                         "addedEntries": sorted(n for n in entries if n.startswith(("build/", "licenses/")) or n == "THIRD_PARTY_NOTICES.txt"), "remediation": evidence})
    managed = parents["managed"] if windows else None
    if not windows:
        managed_path = args.managed_package.resolve() if args.managed_package else None
        require(managed_path is not None and managed_path.is_file(), "Pass the retained Linux --managed-package")
        managed = file_row(managed_path, managed_path.relative_to(repo).as_posix())
        require(managed["sha256"] == "0081cd584da74aac7e51187985fbe4ceff3406f960525734633a3ba32768fd80", "Linux managed package drift")
    manifest = {"schemaVersion": 1, "execution": "local-security-rebuild", "build": file_row(build_root / "build.json", (build_root / "build.json").relative_to(repo).as_posix()),
                "managed": managed, "packages": packages, "publicationAllowed": False, "completeVulnerabilityReview": False}
    (output / "packages.json").write_bytes(json_bytes(manifest))
    print("PROTOBUF_51_SECURITY_PACKAGES_CREATED rid=" + build["rid"] + " packages=2 version=" + version + " publication=false")


if __name__ == "__main__":
    main()
