"""Supplement original Windows x64 packages with build-bound license notices."""
import argparse
import gzip
import hashlib
import json
from pathlib import Path
import re
import subprocess
import xml.etree.ElementTree as ET
import zipfile

COMPONENTS = "packaging/release/opencv-5.1.0-windows-components"
INPUTS = "packaging/release/opencv-5.1.0-windows-build-inputs"
BUILD = "854ad54d70d2f22764c4b9a1f9f491dc22be1dbf"
UPSTREAM = {"opencv": "e4f78fbcf1a773fbed69e14500e8b734963eb585", "opencv_contrib": "b67a855188a3d683813731010f6d39ac614733a4"}
LIMITS = dict.fromkeys(("hostedSupplementValidated", "componentAttributionComplete", "licenseReviewComplete",
                       "vulnerabilityReviewComplete", "finalReleaseSbomApproved", "publicationAllowed", "activeIdentityPromoted"), False)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def json_bytes(value):
    return (json.dumps(value, indent=2, ensure_ascii=False) + "\n").encode("utf-8")


def file_row(path, name=None):
    data = path.read_bytes()
    return {"path": name or path.name, "bytes": len(data), "sha256": sha(data)}


def entry_rows(entries):
    return [{"path": name, "bytes": len(data), "sha256": sha(data), "sha1": hashlib.sha1(data).hexdigest()}
            for name, data in sorted(entries.items())]


def read_archive(path):
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(names == [info.orig_filename for info in archive.infolist()], "Noncanonical raw archive path")
        require(len({n.casefold() for n in names}) == len(names), "Duplicate archive path")
        require(all(n and not n.startswith("/") and not re.search(r"(?:^|/)\.{1,2}(?:/|$)|[:\\]", n)
                    and (i.external_attr >> 16) & 0o170000 != 0o120000
                    for n, i in zip(names, archive.infolist())), "Unsafe archive path or symlink")
        require(max((i.file_size for i in archive.infolist()), default=0) <= 512 * 1024**2
                and sum(i.file_size for i in archive.infolist()) <= 2 * 1024**3, "Oversized archive")
        require(archive.testzip() is None, "Archive CRC failure")
        require(not any(n.lower() == ".signature.p7s" for n in names), "Cannot supplement a signed package")
        return {name: archive.read(name) for name in names if not name.endswith("/")}


def write_archive(path, entries):
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for name, data in sorted(entries.items()):
            info = zipfile.ZipInfo(name, (2000, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o100644 << 16
            archive.writestr(info, data)


def checked_file(repo, row):
    data = (repo / row["path"]).read_bytes()
    require(len(data) == row["bytes"] and sha(data) == row["sha256"], "Bound input drift: " + row["path"])
    return data


def make_candidate(repo, original, components, graph, notices, profile, revision, source_licenses):
    entries = dict(original)
    selected = sorted({c for output in graph["nativeOutputs"] for c in output["components"]})
    require(len(selected) == (14 if profile == "full" else 10), "Unexpected profile components")
    native = {n: d for n, d in original.items() if n.startswith("runtimes/")}
    expected = {Path(graph["nodes"][r["file"]]["path"]).name.casefold(): graph["nodes"][r["file"]] for r in graph["nativeOutputs"]}
    require(len(native) == len(expected) == (18 if profile == "full" else 7), "Native inventory count differs")
    for name, data in native.items():
        row = expected[Path(name).name.casefold()]
        require(len(data) == row["bytes"] and sha(data) == row["sha256"], "Package does not match the measured native build")
    additions = dict(source_licenses)
    for component in components["components"]:
        if component["id"] in selected:
            for notice in component["notices"]:
                data = notices[notice["path"]]
                require(len(data) == notice["bytes"] and sha(data) == notice["sha256"], "Notice bytes drifted")
                additions[notice["path"]] = data
    additions["licenses/embedded-source-notices.txt"] = notices["licenses/embedded-source-notices.txt"]
    text = ("OpenCV 5.1.0 Windows x64 " + profile + " candidate notices\n\n"
            "This software is based in part on the work of the Independent JPEG Group.\n\n"
            "Project, OpenCV, contrib and observed build-input notices follow. Original package\n"
            "licenses remain under licenses/opencv-3rdparty. The separate embedded-source-notices.txt\n"
            "preserves leading notices from both profiles, a conservative source inventory.\n"
            "Observed compiler/linker inputs do not identify the final selected archive members\n"
            "or retained sections. Upstream license declarations are not a completed source-level\n"
            "license or vulnerability review. ITT's alternative license texts are both preserved.\n"
            "This local prerelease candidate is not an approved final release.\n\n")
    for name, data in sorted(source_licenses.items()):
        text += name + "\n" + data.decode("utf-8-sig") + "\n\n"
    for component in components["components"]:
        if component["id"] not in selected:
            continue
        text += (component["id"] + " / " + component["version"] + "\nSource: https://github.com/opencv/opencv/tree/"
                 + component["sourceCommit"] + "/" + component["sourceRoot"] + "\nUpstream license declaration: "
                 + component["licenseDeclared"] + "\n")
        for notice in component["notices"]:
            text += "\n" + notice["path"] + "\n" + additions[notice["path"]].decode("utf-8-sig") + "\n"
        text += "\n"
    additions["THIRD_PARTY_NOTICES.txt"] = text.encode("utf-8")
    package_id = "JYPPX.OpenCV.runtime.win-x64" + (".mini" if profile == "mini" else "")
    version = "5.1.0-licenses." + revision[:7]
    parent_name = "build/original-runtime.provenance.json"
    original_provenance = original["build/JYPPX.OpenCV.runtime.provenance.json"]
    parent = json.loads(original_provenance)
    require(parent["PackageId"] == package_id and parent["PackageVersion"] == "5.1.0.0"
            and parent["RuntimeProfile"] == profile and parent["Rid"] == "win-x64"
            and parent["SyntheticRuntimeInputs"] is False, "Parent provenance drift")
    additions[parent_name] = original_provenance
    supplement = {"schemaVersion": 1, "candidateOnly": True, "packageId": package_id, "packageVersion": version,
                  "profile": profile, "rid": "win-x64", "openCvVersion": "5.1.0", "repackagingBaseCommit": revision,
                  "nativeBuildSourceCommit": BUILD, "nativeBuildRunId": 46502898256,
                  "originalPackageSha256": None, "nativeBytesChanged": False,
                  "componentEvidenceSha256": sha((repo / (COMPONENTS + "-evidence.json")).read_bytes()),
                  "components": selected, "parentProvenance": parent_name, "limits": LIMITS}
    nuspecs = [n for n in entries if n.endswith(".nuspec")]
    require(len(nuspecs) == 1, "Ambiguous nuspec")
    package = ET.fromstring(entries[nuspecs[0]])
    ns = package.tag.split("}")[0] + "}"
    metadata = package.find(ns + "metadata")
    require(metadata.find(ns + "id").text == package_id and metadata.find(ns + "version").text == "5.1.0", "Parent package identity drift")
    metadata.find(ns + "version").text = version
    metadata.find(ns + "repository").set("commit", revision)
    license_node = metadata.find(ns + "license")
    license_node.attrib = {"type": "file"}
    license_node.text = "THIRD_PARTY_NOTICES.txt"
    for node in metadata.findall(ns + "licenseUrl"):
        metadata.remove(node)
    ET.register_namespace("", ns[1:-1])
    entries[nuspecs[0]] = ET.tostring(package, encoding="utf-8", xml_declaration=True)
    properties_names = [n for n in entries if n.endswith(".psmdcp")]
    require(len(properties_names) == 1, "Ambiguous package properties")
    properties = ET.fromstring(entries[properties_names[0]])
    pns = properties.tag.split("}")[0] + "}"
    properties.find(pns + "version").text = version
    entries[properties_names[0]] = ET.tostring(properties, encoding="utf-8", xml_declaration=True)
    return entries, additions, supplement, parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--revision", required=True)
    args = parser.parse_args()
    repo, output = args.repository_root.resolve(), args.output.resolve()
    require(re.fullmatch(r"[a-f0-9]{40}", args.revision) and not output.exists(), "Expected fixed revision and fresh output")
    components = json.loads((repo / (COMPONENTS + "-evidence.json")).read_bytes())
    inputs = json.loads((repo / (INPUTS + "-evidence.json")).read_bytes())
    require(components["buildSourceCommit"] == inputs["executedSourceCommit"] == BUILD
            and components["rid"] == "win-x64" and components["limits"]["publicationAllowed"] is False, "Measured source identity differs")
    for row in components["references"] + components["retainedFiles"]:
        checked_file(repo, row)
    source_licenses = {"licenses/project/LICENSE.txt": (repo / "LICENSE").read_bytes()}
    for name, commit in UPSTREAM.items():
        path = repo.parent / "opencv-source" / (name + "-5.1.0")
        source_licenses["licenses/" + name + "/LICENSE.txt"] = subprocess.check_output(["git", "-C", str(path), "show", commit + ":LICENSE"])
    notices = read_archive(repo / COMPONENTS / "source-notices.zip")
    source_root = repo / "artifacts/opencv-5.1.0-windows-build-inputs" / BUILD / "artifacts"
    output.mkdir(parents=True)
    packages, originals = [], []
    for profile in ("full", "mini"):
        variant = next(v for v in components["variants"] if v["profile"] == profile)
        graph = json.loads(gzip.decompress(checked_file(repo, variant["graph"])))
        producer_path = repo / INPUTS / profile / "producer/producer.json"
        producer_bound = next(v for v in inputs["variants"] if v["profile"] == profile)["producerFiles"][0]
        producer = json.loads(checked_file(repo, producer_bound))
        package_id = "JYPPX.OpenCV.runtime.win-x64" + (".mini" if profile == "mini" else "")
        original_row = next(p for p in producer["packages"] if p["path"] == package_id + ".5.1.0.nupkg")
        original_path = source_root / ("windows-x64-51-input-producer-" + profile) / "packages" / original_row["path"]
        original_file = file_row(original_path, original_path.relative_to(repo).as_posix())
        require(original_file["sha256"] == original_row["sha256"] and original_file["bytes"] == original_row["bytes"], "Original archive drift")
        original = read_archive(original_path)
        entries, additions, supplement, parent = make_candidate(repo, original, components, graph, notices, profile, args.revision, source_licenses)
        supplement["originalPackageSha256"] = original_file["sha256"]
        additions["build/third-party-supplement.json"] = json_bytes(supplement)
        require(not set(entries).intersection(additions), "Supplement collides with original entries")
        entries.update(additions)
        parent.update({"OriginalPackageVersion": parent["PackageVersion"], "PackageVersion": "5.1.0.0-licenses." + args.revision[:7],
                       "ThirdPartySupplement": "build/third-party-supplement.json", "ParentProvenance": supplement["parentProvenance"]})
        parent["LicenseFiles"] += [{"PackagePath": n, "SourcePath": "build-bound-notice:" + components["buildSourceCommit"]}
                                   for n in sorted(additions) if n.startswith("licenses/")]
        entries["build/JYPPX.OpenCV.runtime.provenance.json"] = json_bytes(parent)
        types = ET.fromstring(entries["[Content_Types].xml"])
        tns = types.tag.split("}")[0] + "}"
        for ext in sorted({Path(n).suffix[1:] for n in entries} - {""}):
            if not any(t.attrib.get("Extension") == ext for t in types):
                ET.SubElement(types, tns + "Default", {"Extension": ext, "ContentType": "application/json" if ext == "json" else "text/plain"})
        entries["[Content_Types].xml"] = ET.tostring(types, encoding="utf-8", xml_declaration=True)
        path = output / (package_id + "." + supplement["packageVersion"] + ".nupkg")
        write_archive(path, entries)
        require(read_archive(path) == entries, "Written archive differs")
        changed = sorted(n for n in original if original[n] != entries[n])
        require(set(changed) == {next(n for n in original if n.endswith(".nuspec")), next(n for n in original if n.endswith(".psmdcp")),
                                 "[Content_Types].xml", "build/JYPPX.OpenCV.runtime.provenance.json"}, "Unexpected parent payload change")
        write_archive(output / (profile + "-additions.zip"), additions)
        packages.append({**supplement, **file_row(path, path.relative_to(repo).as_posix()), "original": original_file,
                         "addedEntries": sorted(additions), "changedEntries": changed, "entries": entry_rows(entries),
                         "originalEntries": entry_rows(original), "additions": file_row(output / (profile + "-additions.zip"))})
        originals.append(producer_bound)
        print("WINDOWS_51_THIRD_PARTY_PACKAGE_OK profile=" + profile + " notices=" + str(len(additions)) + " native_unchanged=true")
    managed = source_root / "windows-x64-51-input-producer-full/packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg"
    (output / "packages.json").write_bytes(json_bytes({"packages": packages, "managed": file_row(managed, managed.relative_to(repo).as_posix()), "producers": originals}))


if __name__ == "__main__":
    main()
