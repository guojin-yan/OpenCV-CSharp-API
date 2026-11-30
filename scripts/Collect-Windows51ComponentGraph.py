"""Derive MSVC compilation/archive/link input provenance from retained snapshots.

Archive membership and link inputs do not identify the members or sections that
the linker ultimately selected. License and vulnerability approval stay separate.
"""
import argparse
from collections import Counter, defaultdict
import hashlib
import gzip
import importlib.util
import json
import ntpath
from pathlib import Path
import re
import struct
import subprocess
import zipfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def coff_archive(data):
    """Read Microsoft COFF archives, including both checked linker indexes."""
    require(data.startswith(b"!<arch>\n"), "COFF archive magic missing")
    offset, raw, names = 8, [], None
    while offset < len(data):
        header = data[offset:offset + 60]
        require(len(header) == 60 and header[58:] == b"`\n", "Malformed COFF member header")
        require(re.fullmatch(rb"[0-9]+ *", header[48:58]) is not None, "Invalid COFF member length")
        size = int(header[48:58])
        start, end = offset + 60, offset + 60 + size
        require(end <= len(data), "Truncated COFF member")
        name, body = header[:16].decode("ascii").rstrip(), data[start:end]
        require(name, "Missing COFF member name")
        raw.append((offset, name, body))
        if name == "//":
            require(names is None, "Duplicate COFF long-name table")
            names = body
        if size % 2:
            require(data[end:end + 1] == b"\n", "Invalid COFF alignment padding")
        offset = end + size % 2
    require(offset == len(data) and len(raw) >= 3 and [r[1] for r in raw[:2]] == ["/", "/"],
            "Two Microsoft COFF linker indexes required")
    require(sum(name == "/" for _, name, _ in raw) == 2, "Unexpected COFF linker index")
    members = []
    starts = set()
    if names is not None:
        position = 0
        while position < len(names):
            starts.add(position)
            end = names.find(b"\0", position)
            require(end >= 0 and end > position, "Malformed COFF long-name entry")
            position = end + 1
    for member_offset, name, body in raw[2:]:
        if name == "//":
            continue
        if name.startswith("/"):
            require(re.fullmatch(r"/[0-9]+", name) is not None and names is not None,
                    "Invalid COFF long-name reference")
            index = int(name[1:])
            require(index in starts, "COFF long-name reference is not an entry boundary")
            name = names[index:names.index(b"\0", index)].decode("utf-8")
        else:
            require(name.endswith("/"), "Malformed COFF short name")
            name = name[:-1]
        # LIB.exe preserves absolute drive paths for flattened OBJECT libraries.
        # These are metadata only; member names never become extraction paths.
        relative = name[3:] if re.match(r"^[A-Za-z]:[\\/]", name) else name
        require(name and relative and not re.search(r'[\x00-\x1f:*?"<>|]', relative) and
                not ntpath.isabs(relative) and all(part not in ("", ".", "..")
                for part in relative.replace("\\", "/").split("/")), "Unsafe COFF member name")
        require(len(body) >= 20, "Truncated COFF object")
        imported = None
        if body[:4] == b"\0\0\xff\xff":
            version, machine = struct.unpack_from("<HH", body, 4)
            require(machine == 0x8664, "COFF object is not AMD64")
            if version == 0:
                payload_size = struct.unpack_from("<I", body, 12)[0]
                require(payload_size == len(body) - 20, "Import object payload size differs")
                strings = body[20:].split(b"\0")
                require(len(strings) in (3, 4) and strings[-1] == b"" and all(strings[:-1]),
                        "Malformed import object strings")
                imported = strings[1].decode("ascii").lower()
                require(re.fullmatch(r"[a-z0-9_.-]+\.dll", imported), "Invalid import DLL identity")
            else:
                require(version == 2 and len(body) >= 56 and
                        body[12:28] == bytes.fromhex("c7a1bad1eebaa94baf20faf66aa4dcb8"), "Invalid bigobj header")
        else:
            require(struct.unpack_from("<H", body)[0] == 0x8664, "COFF object is not AMD64")
        members.append({"offset": member_offset, "name": name, "bytes": len(body), "sha256": sha(body),
                        "importDll": imported})
    offsets = {m["offset"] for m in members}
    require(members, "COFF archive has no object members")
    first, second = raw[0][2], raw[1][2]
    require(len(first) >= 4 and len(second) >= 8, "Truncated COFF linker index")
    count = struct.unpack_from(">I", first)[0]
    require(count <= (len(first) - 4) // 4, "Truncated first COFF index")
    first_offsets = list(struct.unpack_from(f">{count}I", first, 4))
    first_names = first[4 + 4 * count:].split(b"\0")
    require(first_names[-1] == b"" and len(first_names) == count + 1 and all(first_names[:-1]),
            "First COFF symbol names differ")
    member_count = struct.unpack_from("<I", second)[0]
    require(member_count <= (len(second) - 8) // 4, "Truncated second COFF member index")
    second_offsets = list(struct.unpack_from(f"<{member_count}I", second, 4))
    cursor = 4 + 4 * member_count
    symbol_count = struct.unpack_from("<I", second, cursor)[0]
    cursor += 4
    require(symbol_count <= (len(second) - cursor) // 2, "Truncated second COFF symbol index")
    indices = list(struct.unpack_from(f"<{symbol_count}H", second, cursor))
    second_names = second[cursor + 2 * symbol_count:].split(b"\0")
    require(second_names[-1] == b"" and len(second_names) == symbol_count + 1 and all(second_names[:-1]),
            "Second COFF symbol names differ")
    require(len(second_offsets) == len(offsets) and len(set(second_offsets)) == len(offsets) and
            set(second_offsets) == offsets and all(o in offsets for o in first_offsets) and
            all(1 <= i <= member_count for i in indices), "COFF linker index points outside object members")
    require(Counter(zip(first_names[:-1], first_offsets)) ==
            Counter((name, second_offsets[index - 1]) for name, index in zip(second_names[:-1], indices)),
            "COFF linker symbol indexes disagree")
    return {"members": members, "symbols": count, "linkerIndexesAgree": True}


def component(path):
    path = path.casefold()
    match = re.match(r"roots/(?:opencv|build)/3rdparty/([^/]+)/", path)
    families = {"libjpeg-turbo", "libpng", "libtiff", "openjpeg", "libwebp", "zlib", "harfbuzz",
                "protobuf", "flatbuffers", "ittnotify"}
    if match:
        require(match[1] in families, "Unclassified observed third-party source: " + path)
        return match[1]
    if path.startswith(("roots/opencv/modules/flann/", "roots/install/include/opencv2/flann/")):
        return "flann"
    for name in ("annoy", "mscr"):
        if path.startswith("roots/opencv/modules/features/3rdparty/" + name + "/"):
            return name
    if path in ("roots/opencv/modules/core/src/softfloat.cpp", "roots/opencv/modules/core/include/opencv2/core/softfloat.hpp",
                "roots/install/include/opencv2/core/softfloat.hpp"):
        return "softfloat-fdlibm"
    require("/3rdparty/" not in path or path.startswith("roots/build/3rdparty/lib/"),
            "Unclassified observed third-party input: " + path)
    return None


def derive(directory, parser, nasm_directory):
    manifest = json.loads((directory / "manifest.json").read_bytes())
    producer = json.loads((directory.parent / "producer.json").read_bytes())
    parser.audit_snapshot(directory, producer)
    internal = sorted(manifest["files"], key=lambda f: f["path"].casefold())
    external = sorted(manifest["externalToolchainInputs"], key=lambda f: f["path"].casefold())
    nodes = [{"path": f["path"], "retained": f["retained"], "bytes": f["bytes"], "sha256": f["sha256"],
              "toolchain": False} for f in internal]
    nodes += [{**f, "toolchain": True} for f in external]
    ids = {f["originalPath"].casefold(): i for i, f in enumerate(internal)}
    ids.update({f["path"].casefold(): len(internal) + i for i, f in enumerate(external)})
    logical = {f["path"].casefold(): i for i, f in enumerate(internal)}
    groups, compiles, archives, imports, links = [], {}, {}, {}, {}
    original_by_path = {ntpath.normpath(f["originalPath"]).casefold(): i for i, f in enumerate(internal)}
    root = ntpath.normpath(manifest["roots"]["opencv"]).rstrip("\\") + "\\"
    reproduction = json.loads((nasm_directory / "reproduction.json").read_bytes())
    require(reproduction["kind"] == "windows-51-nasm-input-reproduction" and reproduction["upstreamCommit"] == producer["upstream"]["opencvCommit"] and
            reproduction["timestampNormalization"] == {"offset": 4, "bytes": 4, "replacement": "00000000"} and
            not reproduction["originalObjectsModified"] and not reproduction["originalPackagesModified"] and not reproduction["publicationAllowed"],
            "NASM reproduction identity differs")
    for source in reproduction["sourceFiles"]:
        path = source["path"]
        require(path.startswith("3rdparty/libjpeg-turbo/simd/") and ".." not in path.split("/") and ":" not in path and "\\" not in path,
                "Unsafe NASM source path")
        data = (nasm_directory / "source" / path).read_bytes()
        require(len(data) == source["bytes"] and sha(data) == source["sha256"] and
                hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest() == source["gitBlob"], "NASM source bytes differ")
        require(("roots/opencv/" + path).casefold() not in logical, "NASM supplement replaced original tracking evidence")
        node_id = len(nodes)
        nodes.append({"path": "roots/opencv/" + path, "retained": True, "bytes": source["bytes"], "sha256": source["sha256"],
                      "toolchain": False, "supplement": "nasm-reproduction", "gitBlob": source["gitBlob"]})
        logical[nodes[-1]["path"].casefold()] = node_id
        original_by_path[ntpath.normpath(root + path.replace("/", "\\")).casefold()] = node_id
    variants = [v for v in reproduction["variants"] if v["profile"] == producer["profile"]]
    require(len(variants) == 1 and variants[0]["manifestSha256"] == sha((directory / "manifest.json").read_bytes()), "NASM original manifest differs")
    nasm_records = variants[0]["objects"]
    for row in nasm_records:
        object_id = logical.get(row["object"].casefold())
        require(object_id is not None, "NASM reproduction object is not retained: " + row["object"])
        source_id = original_by_path.get(ntpath.normpath(root + row["source"].replace("/", "\\")).casefold())
        require(source_id is not None, "NASM reproduction source is not retained: " + row["source"])
        dependencies = []
        for relative in row["observedInputs"]:
            dependency = original_by_path.get(ntpath.normpath(root + relative.replace("/", "\\")).casefold())
            require(dependency is not None, "NASM dependency is not retained: " + relative)
            dependencies.append(dependency)
        data = (nasm_directory / producer["profile"] / Path(row["object"]).name).read_bytes()
        normalized_data = data[:4] + b"\0" * 4 + data[8:]
        require(len(data) == nodes[object_id]["bytes"] == row["bytes"] and sha(data) == row["reproducedSha256"] and
                nodes[object_id]["sha256"] == row["sha256"] and row["timestampOnlyDifferenceVerified"] and
                row["normalizedSha256"] == sha(normalized_data), "NASM reproduction bytes differ")
        compiles[object_id] = {"object": object_id, "source": source_id, "readGroup": None, "writeGroup": None,
                               "kind": "nasm", "dependencies": sorted(set(dependencies)), "reproduction": row}
    with zipfile.ZipFile(directory / "msvc-build-inputs.zip") as bundle:
        names = {n.casefold(): n for n in bundle.namelist()}
        def contents(node):
            require(nodes[node]["retained"], "Graph requires an unretained input")
            return bundle.read(names[nodes[node]["path"].casefold()])
        for row in nasm_records:
            data = contents(logical[row["object"].casefold()])
            require(sha(data[:4] + b"\0" * 4 + data[8:]) == row["normalizedSha256"], "Original assembler object differs outside timestamp")
        project = variants[0]["project"]
        project_bytes = bundle.read(names[project["path"].casefold()])
        require(len(project_bytes) == project["bytes"] and sha(project_bytes) == project["sha256"], "Original assembler rule bytes differ")
        for log in sorted(manifest["trackingLogs"], key=lambda row: row["path"].casefold()):
            match = re.fullmatch(r"(CL(?:\.\d+)?|Lib-link|link)\.(read|write)\.\d+\.tlog", Path(log["path"]).name, re.I)
            require(match, "Unknown MSVC tracking phase")
            for row in parser.tracking_groups(bundle.read(names[log["path"].casefold()])):
                groups.append({"log": logical[log["path"].casefold()], "phase": match[1].split(".")[0].lower(),
                               "operation": match[2].lower(), "primary": [ids[p.casefold()] for p in row["primaries"]],
                               "files": [ids[p.casefold()] for p in row["files"]]})
        def parent(group):
            return str(Path(nodes[group["log"]]["path"]).parent).casefold()
        def suffix(node, ending):
            return not nodes[node]["toolchain"] and nodes[node]["path"].lower().endswith(ending)
        read_by_parent = defaultdict(list)
        for index, group in enumerate(groups):
            if group["operation"] == "read":
                read_by_parent[(parent(group), group["phase"])].append(index)
        for write_id, group in enumerate(groups):
            if group["operation"] != "write":
                continue
            reads = read_by_parent[(parent(group), group["phase"])]
            if group["phase"] == "cl":
                for obj in [n for n in group["files"] if suffix(n, ".obj")]:
                    basename = Path(nodes[obj]["path"]).stem.casefold()
                    candidates = [s for s in group["primary"] if Path(nodes[s]["path"]).name.casefold() == basename]
                    if not candidates:
                        candidates = [s for s in group["primary"] if Path(nodes[s]["path"]).stem.casefold() == basename]
                    require(len(candidates) == 1, "Ambiguous compiler source/object name: " + nodes[obj]["path"])
                    source = candidates[0]
                    matching = [r for r in reads if source in groups[r]["primary"]]
                    require(len(matching) == 1 and obj not in compiles, "Ambiguous compiler read/write grouping")
                    compiles[obj] = {"object": obj, "source": source, "readGroup": matching[0], "writeGroup": write_id,
                                     "kind": "cl", "dependencies": []}
            else:
                matching = [r for r in reads if groups[r]["primary"] == group["primary"]]
                require(len(matching) == 1, "Unpaired linker/librarian tracking groups")
                read_id = matching[0]
                inputs = sorted(set(groups[read_id]["primary"] + groups[read_id]["files"]))
                if group["phase"] == "lib-link":
                    outputs = [n for n in group["files"] if suffix(n, ".lib")]
                    require(len(outputs) == 1 and outputs[0] not in archives, "Ambiguous librarian output")
                    output = outputs[0]
                    parsed = coff_archive(contents(output))
                    objects = [n for n in inputs if suffix(n, ".obj")]
                    pool = defaultdict(list)
                    for obj in objects:
                        pool[(nodes[obj]["bytes"], nodes[obj]["sha256"])].append(obj)
                    bound = []
                    for member in parsed["members"]:
                        key = (member["bytes"], member["sha256"])
                        require(not member["importDll"] and pool[key], "COFF member differs from original compiler objects")
                        member_path = member["name"].replace("/", "\\").casefold()
                        matches = [n for n in pool[key] if internal[n]["originalPath"].casefold().endswith("\\" + member_path) or
                                   internal[n]["originalPath"].casefold() == member_path]
                        require(len(matches) == 1, "Ambiguous original COFF member path/object mapping")
                        pool[key].remove(matches[0])
                        bound.append({**member, "object": matches[0]})
                    require(not any(pool.values()), "Librarian input omitted from COFF archive")
                    archives[output] = {"file": output, "readGroup": read_id, "writeGroup": write_id,
                                        "symbols": parsed["symbols"], "members": bound}
                else:
                    outputs = [n for n in group["files"] if suffix(n, ".dll") or suffix(n, ".exe")]
                    require(len(outputs) == 1 and outputs[0] not in links, "Ambiguous linker output")
                    links[outputs[0]] = {"file": outputs[0], "readGroup": read_id, "writeGroup": write_id, "inputs": inputs}
        for i, node in enumerate(internal):
            if node["retained"] and node["path"].lower().endswith(".lib") and i not in archives:
                parsed = coff_archive(contents(i))
                dlls = {m["importDll"] for m in parsed["members"] if m["importDll"]}
                require(len(dlls) == 1, "Import archive target missing or ambiguous: " + node["path"])
                imports[i] = {"file": i, "dll": dlls.pop(), "symbols": parsed["symbols"], "members": parsed["members"]}
        native = {Path(b["buildEntry"]).name.casefold(): logical[b["buildEntry"].casefold()]
                  for b in manifest["context"]["nativeBindings"]}
        require(all(n in links for n in native.values()), "Packaged native output lacks actual link tracking")
        expected_objects = {i for i, f in enumerate(internal) if f["retained"] and f["path"].lower().endswith(".obj")}
        require(set(compiles) == expected_objects and len(nasm_records) == 27, "Retained compiler object inventory is incomplete")
        module_rows = []
        for name, root in sorted(native.items()):
            visited, active, files, used_objects, used_archives, used_dlls = set(), set(), set(), set(), set(), set()
            def walk(node):
                require(node not in active, "Cyclic link provenance")
                if node in visited:
                    return
                visited.add(node)
                active.add(node)
                files.add(node)
                if node in links:
                    used_dlls.add(node)
                    for child in links[node]["inputs"]:
                        walk(child)
                elif node in imports:
                    require(imports[node]["dll"] in native, "Import archive resolves outside packaged native closure")
                    walk(native[imports[node]["dll"]])
                elif node in archives:
                    used_archives.add(node)
                    for member in archives[node]["members"]:
                        walk(member["object"])
                elif suffix(node, ".obj"):
                    require(node in compiles, "Linked object lacks compiler source/dependency proof: " + nodes[node]["path"])
                    used_objects.add(node)
                    compilation = compiles[node]
                    if compilation["kind"] == "nasm":
                        files.update([compilation["source"]] + compilation["dependencies"])
                    else:
                        read = groups[compilation["readGroup"]]
                        files.update(read["primary"] + read["files"])
                elif suffix(node, ".lib"):
                    raise ValueError("Unresolved internal library")
                active.remove(node)
            walk(root)
            observed = sorted(n for n in files if not nodes[n]["toolchain"] and not suffix(n, ".obj") and
                              not suffix(n, ".lib") and not suffix(n, ".dll"))
            components = sorted({component(nodes[n]["path"]) for n in observed} - {None})
            module_rows.append({"file": root, "objects": sorted(used_objects), "archives": sorted(used_archives),
                                "dlls": sorted(used_dlls), "observedInputs": observed,
                                "externalInputs": sorted(n for n in files if nodes[n]["toolchain"]), "components": components})
    return {"schemaVersion": 1, "profile": producer["profile"], "rid": "win-x64", "sourceCommit": producer["sourceCommit"],
            "runId": producer["runId"], "nodes": nodes, "trackingGroups": groups,
            "compilations": sorted(compiles.values(), key=lambda row: row["object"]),
            "archives": sorted(archives.values(), key=lambda row: row["file"]),
            "importLibraries": sorted(imports.values(), key=lambda row: row["file"]),
            "links": sorted(links.values(), key=lambda row: row["file"]), "nativeOutputs": module_rows,
            "limits": {"linkerSelectedMembersKnown": False, "finalSectionRetentionKnown": False,
                       "componentAttributionComplete": False, "licenseReviewComplete": False,
                       "vulnerabilityReviewComplete": False, "finalReleaseSbomApproved": False, "publicationAllowed": False}}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--run-root", type=Path, required=True)
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--nasm-reproduction", type=Path, required=True)
    args = cli.parse_args()
    spec = importlib.util.spec_from_file_location("retained_inputs", Path(__file__).with_name("Measure-Windows51BuildInputEvidence.py"))
    parser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parser)
    args.output.mkdir(parents=True, exist_ok=True)
    for profile in ("full", "mini"):
        directory = args.run_root / "artifacts" / f"windows-x64-51-input-producer-{profile}" / "build-inputs"
        graph = derive(directory, parser, args.nasm_reproduction)
        data = (json.dumps(graph, separators=(",", ":")) + "\n").encode()
        (args.output / (profile + "-graph.json.gz")).write_bytes(gzip.compress(data, mtime=0))
        print(json.dumps({"profile": profile, "compilations": len(graph["compilations"]), "archives": len(graph["archives"]),
                          "members": sum(len(a["members"]) for a in graph["archives"]), "imports": len(graph["importLibraries"]),
                          "nativeOutputs": len(graph["nativeOutputs"]),
                          "components": sorted({c for row in graph["nativeOutputs"] for c in row["components"]})}), flush=True)


if __name__ == "__main__":
    main()
