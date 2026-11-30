"""Verify retained Windows component provenance and reject graph/archive drift."""
import argparse
import copy
import gzip
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import shutil
import struct
import tempfile
import zipfile

PREFIX = "packaging/release/opencv-5.1.0-windows-components"
LIMITS = dict.fromkeys(("linkerSelectedMembersKnown", "finalSectionRetentionKnown", "componentAttributionComplete",
                       "licenseReviewComplete", "vulnerabilityReviewComplete", "finalReleaseSbomApproved", "publicationAllowed"), False)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def load_module(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def validate_graph(graph, collector):
    require(graph["schemaVersion"] == 1 and graph["limits"] == LIMITS and graph["rid"] == "win-x64" and
            graph["sourceCommit"] == "854ad54d70d2f22764c4b9a1f9f491dc22be1dbf" and graph["runId"] == "46502898256",
            "Component graph identity/limits differ")
    nodes, groups = graph["nodes"], graph["trackingGroups"]
    require(len({n["path"].casefold() for n in nodes}) == len(nodes), "Duplicate component graph node")
    for node in nodes:
        if not node["toolchain"]:
            require(re.fullmatch(r"roots/[a-z-]+/[^:\\]+", node["path"]) and
                    not re.search(r"(?:^|/)\.\.?(?:/|$)", node["path"]), "Unsafe internal graph node")
        if node["retained"]:
            require(node["bytes"] >= 0 and re.fullmatch(r"[a-f0-9]{64}", node["sha256"]), "Invalid retained graph node")
    def valid(index):
        require(type(index) is int and 0 <= index < len(nodes), "Graph edge references missing node")
        return nodes[index]
    for group in groups:
        require(valid(group["log"])["path"].lower().endswith(".tlog") and group["operation"] in ("read", "write") and
                group["phase"] in ("cl", "lib-link", "link") and group["primary"], "Malformed tracking group")
        for index in group["primary"] + group["files"]:
            valid(index)
    compiles = {r["object"]: r for r in graph["compilations"]}
    archives = {r["file"]: r for r in graph["archives"]}
    imports = {r["file"]: r for r in graph["importLibraries"]}
    links = {r["file"]: r for r in graph["links"]}
    for mapping, rows in ((compiles, graph["compilations"]), (archives, graph["archives"]),
                          (imports, graph["importLibraries"]), (links, graph["links"])):
        require(len(mapping) == len(rows), "Duplicated compiler/archive/link output")
        for node in mapping:
            valid(node)
    objects = {i for i, n in enumerate(nodes) if n["retained"] and not n["toolchain"] and n["path"].lower().endswith(".obj")}
    require(compiles.keys() == objects and len([r for r in compiles.values() if r["kind"] == "nasm"]) == 27,
            "Compiler/NASM object closure differs")
    for obj, row in compiles.items():
        source = valid(row["source"])
        require(source["retained"] and row["source"] != obj, "Compiler source missing or cyclic")
        if row["kind"] == "cl":
            read, write = groups[row["readGroup"]], groups[row["writeGroup"]]
            require(read["phase"] == write["phase"] == "cl" and read["operation"] == "read" and write["operation"] == "write" and
                    row["source"] in read["primary"] and row["source"] in write["primary"] and obj in write["files"] and not row["dependencies"],
                    "Compiler read/source/write binding differs")
        else:
            require(row["kind"] == "nasm" and row["readGroup"] is None and row["writeGroup"] is None and row["dependencies"] and
                    row["reproduction"]["timestampOnlyDifferenceVerified"] and row["reproduction"]["sha256"] == nodes[obj]["sha256"] and
                    source["path"].endswith(row["reproduction"]["source"]), "NASM reproduction binding differs")
            for dependency in row["dependencies"]:
                require(valid(dependency).get("supplement") == "nasm-reproduction", "NASM dependency is not reproduced")
    for file_id, row in {**archives, **links}.items():
        read, write = groups[row["readGroup"]], groups[row["writeGroup"]]
        phase = "lib-link" if file_id in archives else "link"
        require(read["phase"] == write["phase"] == phase and read["operation"] == "read" and write["operation"] == "write" and
                read["primary"] == write["primary"] and file_id in write["files"], "Librarian/link read/write binding differs")
        inputs = sorted(set(read["primary"] + read["files"]))
        if file_id in links:
            require(row["inputs"] == inputs, "Original linker input set differs")
        else:
            member_objects = []
            for member in row["members"]:
                node = valid(member["object"])
                require(member["object"] in compiles and node["sha256"] == member["sha256"] and node["bytes"] == member["bytes"] and
                        member["importDll"] is None, "Archive member differs from original compiler object")
                member_objects.append(member["object"])
            expected = [i for i in inputs if not nodes[i]["toolchain"] and nodes[i]["path"].lower().endswith(".obj")]
            require(len(set(member_objects)) == len(member_objects) and sorted(member_objects) == expected and row["symbols"] > 0,
                    "Static archive member/input closure differs")
    native = graph["nativeOutputs"]
    require(len(native) == (18 if graph["profile"] == "full" else 7) and len({r["file"] for r in native}) == len(native),
            "Native output inventory differs")
    native_names = {Path(valid(r["file"])["path"]).name.casefold(): r["file"] for r in native}
    for row in imports.values():
        require(row["dll"] in native_names and {m["importDll"] for m in row["members"] if m["importDll"]} == {row["dll"]},
                "Import library resolves outside packaged native graph")
    for row in native:
        reached, active, files, used_objects, used_archives, used_dlls = set(), set(), set(), set(), set(), set()
        def walk(node):
            require(node not in active, "Cyclic component graph")
            if node in reached:
                return
            reached.add(node)
            active.add(node)
            files.add(node)
            if node in links:
                used_dlls.add(node)
                for child in links[node]["inputs"]:
                    walk(child)
            elif node in imports:
                walk(native_names[imports[node]["dll"]])
            elif node in archives:
                used_archives.add(node)
                for member in archives[node]["members"]:
                    walk(member["object"])
            elif node in compiles:
                used_objects.add(node)
                compilation = compiles[node]
                if compilation["kind"] == "nasm":
                    files.update([compilation["source"]] + compilation["dependencies"])
                else:
                    read = groups[compilation["readGroup"]]
                    files.update(read["primary"] + read["files"])
            elif not nodes[node]["toolchain"] and nodes[node]["path"].lower().endswith((".obj", ".lib")):
                raise ValueError("Unresolved internal link input")
            active.remove(node)
        require(row["file"] in links, "Native DLL has no link record")
        walk(row["file"])
        observed = sorted(i for i in files if not nodes[i]["toolchain"] and not nodes[i]["path"].lower().endswith((".obj", ".lib", ".dll")))
        expected = {"file": row["file"], "objects": sorted(used_objects), "archives": sorted(used_archives), "dlls": sorted(used_dlls),
                    "observedInputs": observed, "externalInputs": sorted(i for i in files if nodes[i]["toolchain"]),
                    "components": sorted({collector.component(nodes[i]["path"]) for i in observed} - {None})}
        require(row == expected, "Transitive native component closure differs")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parent.parent)
    cli.add_argument("--require-artifacts", action="store_true")
    args = cli.parse_args()
    repo = args.repository_root.resolve()
    collector = load_module(repo / "scripts/Collect-Windows51ComponentGraph.py", "component_graph")
    measure = load_module(repo / "scripts/Measure-Windows51ComponentEvidence.py", "component_measure")
    record = json.loads((repo / (PREFIX + "-evidence.json")).read_bytes())
    def bound(row):
        path = row["path"]
        require(not Path(path).is_absolute() and not re.search(r"(?:^|/)\.\.?(?:/|$)|[:\\]", path), "Unsafe evidence path")
        data = (repo / path).read_bytes()
        require(len(data) == row["bytes"] and sha(data) == row["sha256"], "Evidence bytes drifted: " + path)
        return data
    require(record["status"] == "verified-hosted-windows-link-input-provenance" and record["schemaVersion"] == 1 and
            record["openCvVersion"] == "5.1.0" and record["rid"] == "win-x64" and record["buildRunId"] == 46502898256 and
            record["buildSourceCommit"] == "854ad54d70d2f22764c4b9a1f9f491dc22be1dbf" and record["limits"] == LIMITS,
            "Component evidence identity/limits differ")
    require([r["path"] for r in record["generatorInputs"]] == measure.TOOLS, "Component generator inventory differs")
    for row in record["generatorInputs"]:
        data = (repo / row["path"]).read_bytes().replace(b"\r\n", b"\n")
        require(len(data) == row["bytes"] and sha(data) == row["sha256"], "Component generator bytes differ")
    require([r["path"] for r in record["references"]] == ["packaging/release/opencv-5.1.0-windows-build-inputs-evidence.json",
            "packaging/runtime/patches/opencv-5.1.0-photo-ccm-instance-color-space.patch"], "Component evidence references differ")
    original = json.loads(bound(record["references"][0]))
    bound(record["references"][1])
    require(original["runId"] == record["buildRunId"] and original["executedSourceCommit"] == record["buildSourceCommit"],
            "Actual hosted evidence binding differs")
    names = ["full-graph.json.gz", "mini-graph.json.gz", "official-sources.json.gz", "source-notices.zip", "nasm-reproduction.json", "nasm-reproduction-files.zip"]
    require([r["path"] for r in record["retainedFiles"]] == [PREFIX + "/" + n for n in names], "Retained component file set differs")
    retained = {Path(row["path"]).name: bound(row) for row in record["retainedFiles"]}
    source_data = json.loads(gzip.decompress(retained["official-sources.json.gz"]))
    sources = {s["origin"] + "/" + s["path"]: s for s in source_data["sources"]}
    require(len(sources) == len(source_data["sources"]) == record["officialSources"] and
            source_data["embeddedLeadingNotices"] == record["embeddedLeadingNotices"], "Official source inventory differs")
    for source in sources.values():
        require(source["commit"] == (measure.OPENCV if source["origin"] == "opencv" else measure.CONTRIB) and
                re.fullmatch(r"[a-f0-9]{40}", source["gitBlob"]) and re.fullmatch(r"[a-f0-9]{64}", source["sha256"]) and
                (not source["photoPatchApplied"] or source["path"] == "modules/photo/src/ccm/ccm.cpp"), "Official source proof differs")
    graphs = {}
    require([v["profile"] for v in record["variants"]] == ["full", "mini"], "Component profile inventory differs")
    for variant in record["variants"]:
        profile = variant["profile"]
        require(variant["graph"] == record["retainedFiles"][(0 if profile == "full" else 1)], "Graph byte binding differs")
        graph = json.loads(gzip.decompress(retained[profile + "-graph.json.gz"]))
        validate_graph(graph, collector)
        graphs[profile] = graph
        expected = {"nodes": len(graph["nodes"]), "trackingGroups": len(graph["trackingGroups"]), "compilations": len(graph["compilations"]),
                    "archives": len(graph["archives"]), "archiveMembers": sum(len(a["members"]) for a in graph["archives"]),
                    "importLibraries": len(graph["importLibraries"]), "nativeOutputs": len(graph["nativeOutputs"]),
                    "officialSourceBindings": len(variant["officialSourceBindings"]), "nasmObjects": 27}
        require(variant["summary"] == expected and variant["components"] == sorted({c for r in graph["nativeOutputs"] for c in r["components"]}),
                "Component summary differs")
        observed = sorted({i for row in graph["nativeOutputs"] for i in row["observedInputs"]
                           if re.match(r"roots/(opencv|contrib)/", graph["nodes"][i]["path"], re.I)})
        require([r["node"] for r in variant["officialSourceBindings"]] == observed, "Observed official source omitted")
        for proof in variant["officialSourceBindings"]:
            require(proof["source"] in sources and ("roots/" + proof["source"]).casefold() == graph["nodes"][proof["node"]]["path"].casefold(),
                    "Official source/node binding differs")
    require(len(record["components"]) == 14 and [r["id"] for r in record["components"]] == [s[0] for s in measure.SPECS],
            "Component family inventory differs")
    with zipfile.ZipFile(repo / (PREFIX + "/source-notices.zip")) as bundle:
        require(bundle.testzip() is None, "Source notice CRC failed")
        entries = set()
        for component, spec in zip(record["components"], measure.SPECS):
            name, root, version, license_id, _, _, patterns = spec
            require(component["sourceRoot"] == root and component["version"] == version and component["licenseDeclared"] == license_id and
                    component["sourceCommit"] == measure.OPENCV and component["profiles"] == [v["profile"] for v in record["variants"] if name in v["components"]] and
                    component["notices"], "Component version/license/input declaration differs")
            for notice in component["notices"]:
                require(notice["path"].startswith("licenses/third-party/" + name + "/") and notice["path"] not in entries,
                        "Duplicate or mismatched component notice")
                data = bundle.read(notice["path"])
                require(len(data) == notice["bytes"] and sha(data) == notice["sha256"], "Original component notice bytes differ")
                if not notice["headerOnly"]:
                    require(len(data) == notice["source"]["bytes"] and sha(data) == notice["source"]["sha256"] and
                            hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest() == notice["source"]["gitBlob"],
                            "Original notice Git blob differs")
                entries.add(notice["path"])
            if patterns:
                require(component["versionEvidence"] is not None and len(component["versionEvidence"]["matches"]) == len(patterns) and
                        all(re.fullmatch(pattern, value) for pattern, value in zip(patterns, component["versionEvidence"]["matches"])), "Vendored version proof differs")
        require(set(bundle.namelist()) == entries | {"licenses/embedded-source-notices.txt"}, "Notice archive closure differs")
        require(bundle.read("licenses/embedded-source-notices.txt").decode().count("Source: ") == record["embeddedLeadingNotices"],
                "Embedded leading notice count differs")
    reproduction = json.loads(retained["nasm-reproduction.json"])
    require(reproduction["upstreamCommit"] == measure.OPENCV and reproduction["timestampNormalization"] == {"offset": 4, "bytes": 4, "replacement": "00000000"} and
            reproduction["tool"]["source"]["commit"] == "d41598b3359d39c14e80f56bd8c3749f1d097932" and
            not reproduction["originalObjectsModified"] and not reproduction["originalPackagesModified"] and not reproduction["publicationAllowed"], "NASM reproduction scope differs")
    with zipfile.ZipFile(repo / (PREFIX + "/nasm-reproduction-files.zip")) as bundle:
        require(bundle.testzip() is None, "NASM retained file CRC failed")
        expected = set()
        tool_source = reproduction["tool"]["source"]
        require(tool_source["sha256"] == "f49d357e02f66832744dc75dcc84788d686e3250e158aa9f8ff1cc519ace1273" and
                tool_source["localBuild"]["tool"]["sha256"] == reproduction["tool"]["sha256"] and
                tool_source["localBuild"]["tool"]["bytes"] == reproduction["tool"]["bytes"], "NASM source/build tool binding differs")
        for log in tool_source["localBuild"]["logs"]:
            name = "tool-build/" + Path(log["path"]).name
            data = bundle.read(name)
            require(len(data) == log["bytes"] and sha(data) == log["sha256"], "NASM build log bytes differ")
            expected.add(name)
        for source in reproduction["sourceFiles"]:
            name = "source/" + source["path"]
            data = bundle.read(name)
            require(len(data) == source["bytes"] and sha(data) == source["sha256"] and
                    hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest() == source["gitBlob"], "NASM official source differs")
            expected.add(name)
        for variant in reproduction["variants"]:
            graph = graphs[variant["profile"]]
            compiles = {r["reproduction"]["object"]: r for r in graph["compilations"] if r["kind"] == "nasm"}
            require(len(compiles) == len(variant["objects"]) == 27, "NASM reproduction closure differs")
            for obj in variant["objects"]:
                name = variant["profile"] + "/" + Path(obj["object"]).name
                data = bundle.read(name)
                require(obj == compiles[obj["object"]]["reproduction"] and len(data) == obj["bytes"] and sha(data) == obj["reproducedSha256"] and
                        sha(data[:4] + b"\0" * 4 + data[8:]) == obj["normalizedSha256"], "Reproduced object differs outside timestamp")
                expected.add(name)
        require(set(bundle.namelist()) == expected, "NASM retained archive closure differs")
    fixture_count = 0
    def rejected(action, name):
        nonlocal fixture_count
        try:
            action()
        except (ValueError, KeyError, IndexError, struct.error, UnicodeError):
            fixture_count += 1
            return
        raise ValueError("Guard accepted tampering: " + name)
    graph = graphs["mini"]
    mutations = [lambda g: g["limits"].update(componentAttributionComplete=True), lambda g: g["compilations"].pop(),
                 lambda g: g["trackingGroups"][0]["primary"].append(len(g["nodes"])), lambda g: g["archives"][0]["members"].pop(),
                 lambda g: g["archives"][0]["members"][0].update(sha256="0" * 64), lambda g: g["importLibraries"][0].update(dll="outside.dll"),
                 lambda g: g["nativeOutputs"][0]["components"].append("Eigen"), lambda g: g["nativeOutputs"][0]["observedInputs"].pop(),
                 lambda g: g["nodes"][0].update(path="roots/build/../escape"), lambda g: g["links"][0]["inputs"].pop(),
                 lambda g: g["compilations"][0].update(source=g["compilations"][0]["object"]), lambda g: g["limits"].update(linkerSelectedMembersKnown=True)]
    for index, mutation in enumerate(mutations):
        mutant = copy.deepcopy(graph)
        mutation(mutant)
        rejected(lambda: validate_graph(mutant, collector), "graph-" + str(index))
    def member(name, data):
        header = name.encode().ljust(16) + b"0".ljust(12) + b"0".ljust(6) + b"0".ljust(6) + b"0".ljust(8) + str(len(data)).encode().ljust(10) + b"`\n"
        return header + data + (b"\n" if len(data) % 2 else b"")
    obj = struct.pack("<HHIIIHH", 0x8664, 0, 0, 0, 0, 0, 0)
    offset = 8 + 60 + 10 + 60 + 16
    fixture = b"!<arch>\n" + member("/", struct.pack(">II", 1, offset) + b"x\0") + member("/", struct.pack("<IIIH", 1, offset, 1, 1) + b"x\0") + member("test.obj/", obj)
    require(len(collector.coff_archive(fixture)["members"]) == 1, "COFF positive fixture failed")
    for data in (b"!<thin>\n" + fixture[8:], fixture[:-1], fixture[:66] + b"XX" + fixture[68:],
                 fixture[:72] + struct.pack(">I", offset + 1) + fixture[76:],
                 fixture[:offset] + member("../x.obj/", obj), fixture[:offset] + member("x.obj/", b"\x4c\x01" + obj[2:])):
        rejected(lambda: collector.coff_archive(data), "COFF malformed index/member")
    raw_profiles = 0
    if args.require_artifacts:
        source_archive = repo / "artifacts/opencv-5.1.0-windows-component-graph/1c01b9835044ab463c0c32a8e7a27bba8bea9864/nasm/nasm-2.16.01-source.tar.gz"
        require(source_archive.stat().st_size == tool_source["bytes"] and sha(source_archive.read_bytes()) == tool_source["sha256"], "Original NASM source archive differs")
        bound(tool_source["localBuild"]["tool"])
        parser = load_module(repo / "scripts/Measure-Windows51BuildInputEvidence.py", "msvc_snapshot")
        with tempfile.TemporaryDirectory(prefix="windows51-nasm-verify-") as work:
            directory = Path(work)
            (directory / "reproduction.json").write_bytes(retained["nasm-reproduction.json"])
            with zipfile.ZipFile(repo / (PREFIX + "/nasm-reproduction-files.zip")) as bundle:
                require(all(not Path(n).is_absolute() and ".." not in Path(n).parts and ":" not in n and "\\" not in n for n in bundle.namelist()),
                        "Unsafe retained NASM ZIP path")
                bundle.extractall(directory)
            run_root = repo / "artifacts/opencv-5.1.0-windows-build-inputs/854ad54d70d2f22764c4b9a1f9f491dc22be1dbf"
            for profile in ("full", "mini"):
                actual = collector.derive(run_root / "artifacts" / f"windows-x64-51-input-producer-{profile}" / "build-inputs", parser, directory)
                require(actual == graphs[profile], "Graph differs from original tlogs/archive/object bytes")
                raw_profiles += 1
    print(f"WINDOWS_51_COMPONENT_EVIDENCE_OK profiles=2 components=14/10 compiled_objects=2044 archive_members=1110 native_outputs=25 nasm_reproductions=54 negative_fixtures={fixture_count} raw_profiles={raw_profiles} publication=false")


if __name__ == "__main__":
    main()
