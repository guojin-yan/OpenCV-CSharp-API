"""Bind Windows link-input graphs, official source blobs and original notices."""
import argparse
import gzip
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import shutil
import subprocess
import zipfile

PREFIX = "packaging/release/opencv-5.1.0-windows-components"
OPENCV = "e4f78fbcf1a773fbed69e14500e8b734963eb585"
CONTRIB = "b67a855188a3d683813731010f6d39ac614733a4"
TOOLS = ["scripts/Collect-Windows51ComponentGraph.py", "scripts/Reproduce-Windows51NasmInputs.py",
         "scripts/Measure-Windows51ComponentEvidence.py", "scripts/Test-Windows51ComponentEvidence.py",
         "scripts/Test-Windows51ComponentEvidence.ps1", PREFIX + "-evidence.schema.json"]
SPECS = [
    ("zlib", "3rdparty/zlib", "1.3.2", "Zlib", ["LICENSE"], "zlib.h", [r'#define ZLIB_VERSION "1\.3\.2"']),
    ("libjpeg-turbo", "3rdparty/libjpeg-turbo", "3.1.2", "IJG AND BSD-3-Clause AND Zlib", ["LICENSE.md", "README.ijg"], "CMakeLists.txt", [r'set\(VERSION 3\.1\.2\)']),
    ("libpng", "3rdparty/libpng", "1.6.57", "libpng-2.0", ["LICENSE"], "png.h", [r'libpng version 1\.6\.57']),
    ("libtiff", "3rdparty/libtiff", "4.7.2", "NOASSERTION", ["LICENSE.md"], "tiffvers.h.cmake.in", [r'@LIBTIFF_VERSION@']),
    ("libwebp", "3rdparty/libwebp", "vendored-e4f78fbc", "BSD-3-Clause", ["COPYING"], None, []),
    ("openjpeg", "3rdparty/openjpeg", "2.5.4", "BSD-2-Clause", ["LICENSE"], "CMakeLists.txt", [r'set\(OPENJPEG_VERSION_MAJOR 2\)', r'set\(OPENJPEG_VERSION_MINOR 5\)', r'set\(OPENJPEG_VERSION_BUILD 4\)']),
    ("harfbuzz", "3rdparty/harfbuzz", "14.2.1", "MIT-old", ["COPYING"], "src/hb-version.h", [r'#define HB_VERSION_STRING "14\.2\.1"']),
    ("protobuf", "3rdparty/protobuf", "3.19.1", "BSD-3-Clause", ["LICENSE"], "src/google/protobuf/stubs/common.h", [r'#define GOOGLE_PROTOBUF_VERSION 3019001']),
    ("flatbuffers", "3rdparty/flatbuffers", "25.9.23", "Apache-2.0", ["LICENSE.txt"], "include/flatbuffers/base.h", [r'#define FLATBUFFERS_VERSION_MAJOR 25', r'#define FLATBUFFERS_VERSION_MINOR 9', r'#define FLATBUFFERS_VERSION_REVISION 23']),
    ("ittnotify", "3rdparty/ittnotify", "vendored-e4f78fbc", "GPL-2.0-only OR BSD-3-Clause", ["src/ittnotify/BSD-3-Clause.txt", "src/ittnotify/GPL-2.0-only.txt", "src/ittnotify/ittnotify_config.h:header"], None, []),
    ("annoy", "modules/features/3rdparty/annoy", "vendored-e4f78fbc", "Apache-2.0", ["annoylib.h:header"], None, []),
    ("mscr", "modules/features/3rdparty/mscr", "vendored-e4f78fbc", "BSD-3-Clause", ["chi_table.h:header"], None, []),
    ("flann", "modules/flann", "1.6.10-opencv-fork", "BSD-2-Clause", ["include/opencv2/flann/defines.h:header"], "include/opencv2/flann/config.h", [r'#define FLANN_VERSION_ "1\.6\.10"']),
    ("softfloat-fdlibm", "modules/core/src/softfloat.cpp", "SoftFloat-3c-and-fdlibm", "BSD-3-Clause AND SunPro", [":header"], "", [r'Package, Release 3c', r'FDLIBM licenses']),
]


def sha(data):
    return hashlib.sha256(data).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def source_header(data):
    text = data.decode("utf-8-sig")
    match = re.match(r"(?s)\A(?:\s+|//[^\n]*(?:\n|$)|/\*.*?\*/)+", text)
    require(match and re.search(r"(?i)copyright|licen[cs]e|permission|redistribut", match[0]), "Missing leading source notice")
    return match[0].encode()


class Official:
    def __init__(self, path, commit):
        self.path, self.commit = path, commit
        self.git = ["git", "-C", str(path)]
        rows = subprocess.check_output(self.git + ["ls-tree", "-r", "--name-only", commit]).decode().splitlines()
        self.names = {name.casefold(): name for name in rows}
        require(len(self.names) == len(rows), "Case-colliding official source")
        self.cache = {}

    def prefetch(self, paths):
        paths = sorted({self.names[p.casefold()] for p in paths})
        query = "".join(self.commit + ":" + path + "\n" for path in paths).encode()
        data = subprocess.check_output(self.git + ["cat-file", "--batch"], input=query)
        offset = 0
        for path in paths:
            end = data.index(b"\n", offset)
            oid, kind, count = data[offset:end].split()
            require(kind == b"blob", "Official source is not a Git blob")
            start, count = end + 1, int(count)
            body = data[start:start + count]
            require(data[start + count:start + count + 1] == b"\n", "Invalid Git blob stream")
            self.cache[path] = (oid.decode(), body)
            offset = start + count + 1
        require(offset == len(data), "Git blob stream trailer")

    def get(self, path):
        path = self.names[path.casefold()]
        if path not in self.cache:
            self.prefetch([path])
        oid, data = self.cache[path]
        return {"path": path, "commit": self.commit, "gitBlob": oid, "bytes": len(data), "sha256": sha(data)}, data


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--run-root", type=Path, required=True)
    cli.add_argument("--graph-root", type=Path, required=True)
    cli.add_argument("--opencv-source", type=Path, required=True)
    cli.add_argument("--contrib-source", type=Path, required=True)
    args = cli.parse_args()
    repo = Path(__file__).resolve().parent.parent
    target = repo / PREFIX
    target.mkdir(parents=True, exist_ok=True)
    def bound(path):
        data = path.read_bytes()
        return {"path": path.relative_to(repo).as_posix(), "bytes": len(data), "sha256": sha(data)}
    def retain(path, name):
        dest = target / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, dest)
        return bound(dest)
    official = {"opencv": Official(args.opencv_source, OPENCV), "contrib": Official(args.contrib_source, CONTRIB)}
    graphs = {p: json.loads(gzip.decompress((args.graph_root / (p + "-graph.json.gz")).read_bytes())) for p in ("full", "mini")}
    needed = {"opencv": set(), "contrib": set()}
    for graph in graphs.values():
        for row in graph["nativeOutputs"]:
            for node_id in row["observedInputs"]:
                path = graph["nodes"][node_id]["path"]
                match = re.fullmatch(r"roots/(opencv|contrib)/(.*)", path, re.I)
                if match:
                    needed[match[1].lower()].add(match[2].casefold())
    legal = re.compile(r"(?i)^(?:licen[cs]e|copying|copyright|notice|patents|authors)(?:[._-].*)?$")
    for name, root, _, _, paths, version_file, _ in SPECS:
        for p in paths:
            needed["opencv"].add((root + "/" + p.removesuffix(":header") if not root.endswith(".cpp") else root).casefold())
        if version_file is not None:
            needed["opencv"].add((root + "/" + version_file if version_file else root).casefold())
        needed["opencv"].update(path for path, canonical in official["opencv"].names.items()
                                 if path.startswith(root.casefold() + "/") and legal.fullmatch(Path(canonical).name))
    for name in needed:
        official[name].prefetch(needed[name])
    source_rows, variant_rows, payload = {}, [], {}
    for profile, graph in graphs.items():
        directory = args.run_root / "artifacts" / f"windows-x64-51-input-producer-{profile}" / "build-inputs"
        proof = []
        with zipfile.ZipFile(directory / "msvc-build-inputs.zip") as bundle:
            names = {name.casefold(): name for name in bundle.namelist()}
            observed = sorted({i for row in graph["nativeOutputs"] for i in row["observedInputs"]})
            for i in observed:
                node = graph["nodes"][i]
                match = re.fullmatch(r"roots/(opencv|contrib)/(.*)", node["path"], re.I)
                if not match:
                    continue
                origin, relative = match[1].lower(), match[2]
                row, upstream = official[origin].get(relative)
                if node.get("supplement"):
                    data = (args.graph_root / "nasm-reproduction/source" / row["path"]).read_bytes()
                else:
                    data = bundle.read(names[node["path"].casefold()])
                require(sha(data) == node["sha256"] and len(data) == node["bytes"], "Observed source bytes differ")
                expected = upstream
                patched = origin == "opencv" and row["path"] == "modules/photo/src/ccm/ccm.cpp"
                if patched:
                    require(upstream.count(b"    RGBBase_& cs;") == 1, "Photo patch precondition differs")
                    expected = upstream.replace(b"    RGBBase_& cs;", b"    RGBBase_ cs;")
                require(expected.replace(b"\r\n", b"\n") == data.replace(b"\r\n", b"\n"), "Observed source differs from pinned official blob")
                key = origin + "/" + row["path"]
                source_rows[key] = {"origin": origin, **row, "photoPatchApplied": patched}
                proof.append({"node": i, "source": key})
            tiff = [(n, names[n]) for n in names if n.endswith("/tiffvers.h")]
            require(len(tiff) == 1, "Actual generated TIFF version missing")
            version_text = bundle.read(tiff[0][1]).decode()
            require('TIFFLIB_VERSION_STR "LIBTIFF, Version 4.7.2' in version_text, "Generated TIFF version differs")
        graph_file = retain(args.graph_root / (profile + "-graph.json.gz"), profile + "-graph.json.gz")
        variant_rows.append({"profile": profile, "graph": graph_file, "officialSourceBindings": proof,
                             "summary": {"nodes": len(graph["nodes"]), "trackingGroups": len(graph["trackingGroups"]),
                                         "compilations": len(graph["compilations"]), "archives": len(graph["archives"]),
                                         "archiveMembers": sum(len(a["members"]) for a in graph["archives"]),
                                         "importLibraries": len(graph["importLibraries"]), "nativeOutputs": len(graph["nativeOutputs"]),
                                         "officialSourceBindings": len(proof), "nasmObjects": 27},
                             "components": sorted({c for row in graph["nativeOutputs"] for c in row["components"]}),
                             "generatedTiffVersion": {"path": tiff[0][0], "sha256": sha(version_text.encode()), "version": "4.7.2"}})
    components = []
    for name, root, version, license_id, paths, version_file, patterns in SPECS:
        notices = []
        additional = [canonical[len(root) + 1:] for path, canonical in official["opencv"].names.items()
                      if path.startswith(root.casefold() + "/") and legal.fullmatch(Path(canonical).name)]
        for relative in sorted(set(paths + additional)):
            header = relative.endswith(":header")
            original = root if root.endswith(".cpp") else root + "/" + relative.removesuffix(":header")
            source, body = official["opencv"].get(original)
            data = source_header(body) if header else body
            entry = "licenses/third-party/" + name + "/" + (Path(root).name if root.endswith(".cpp") else relative.removesuffix(":header")) + (".notice.txt" if header else "")
            payload[entry] = data
            notices.append({"path": entry, "bytes": len(data), "sha256": sha(data), "source": source, "headerOnly": header})
        version_proof = None
        if version_file is not None:
            source, body = official["opencv"].get(root + "/" + version_file if version_file else root)
            matches = [re.search(pattern, body.decode()) for pattern in patterns]
            require(all(matches), "Vendored version proof differs: " + name)
            version_proof = {"source": source, "matches": [match[0] for match in matches]}
        components.append({"id": name, "version": version, "licenseDeclared": license_id, "sourceRoot": root,
                           "sourceCommit": OPENCV, "profiles": [v["profile"] for v in variant_rows if name in v["components"]],
                           "notices": notices, "versionEvidence": version_proof})
    leading = []
    for key, source in sorted(source_rows.items()):
        try:
            _, body = official[source["origin"]].get(source["path"])
            notice = source_header(body)
        except (UnicodeError, ValueError):
            continue
        leading.append("Source: " + key + "\n" + notice.decode())
    payload["licenses/embedded-source-notices.txt"] = ("\n\n".join(leading) + "\n").encode()
    def write_zip(path, entries):
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name, data in sorted(entries.items()):
                entry = zipfile.ZipInfo(name, date_time=(2000, 1, 1, 0, 0, 0))
                entry.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(entry, data)
    write_zip(target / "source-notices.zip", payload)
    nasm_root = args.graph_root / "nasm-reproduction"
    reproduction_file = retain(nasm_root / "reproduction.json", "nasm-reproduction.json")
    nasm_files = {p.relative_to(nasm_root).as_posix(): p.read_bytes() for p in nasm_root.rglob("*") if p.is_file() and p.name != "reproduction.json"}
    reproduction = json.loads((nasm_root / "reproduction.json").read_bytes())
    for log in reproduction["tool"]["source"]["localBuild"]["logs"]:
        data = (repo / log["path"]).read_bytes()
        require(len(data) == log["bytes"] and sha(data) == log["sha256"], "NASM local build log differs")
        nasm_files["tool-build/" + Path(log["path"]).name] = data
    write_zip(target / "nasm-reproduction-files.zip", nasm_files)
    source_data = {"schemaVersion": 1, "sources": [source_rows[key] for key in sorted(source_rows)], "embeddedLeadingNotices": len(leading)}
    (target / "official-sources.json.gz").write_bytes(gzip.compress((json.dumps(source_data, separators=(",", ":")) + "\n").encode(), mtime=0))
    sources = []
    for path in TOOLS:
        data = (repo / path).read_bytes().replace(b"\r\n", b"\n")
        sources.append({"path": path, "bytes": len(data), "sha256": sha(data)})
    retained = [bound(target / name) for name in ("full-graph.json.gz", "mini-graph.json.gz", "official-sources.json.gz", "source-notices.zip", "nasm-reproduction.json", "nasm-reproduction-files.zip")]
    graph_limits = next(iter(graphs.values()))["limits"]
    require(all(graph["limits"] == graph_limits for graph in graphs.values()), "Profile limits differ")
    record = {"$schema": PREFIX.split("/")[-1] + "-evidence.schema.json", "schemaVersion": 1,
              "status": "verified-hosted-windows-link-input-provenance", "openCvVersion": "5.1.0", "rid": "win-x64",
              "buildRunId": 46502898256, "buildSourceCommit": "854ad54d70d2f22764c4b9a1f9f491dc22be1dbf",
              "references": [bound(repo / "packaging/release/opencv-5.1.0-windows-build-inputs-evidence.json"),
                             bound(repo / "packaging/runtime/patches/opencv-5.1.0-photo-ccm-instance-color-space.patch")],
              "generatorInputs": sources, "retainedFiles": retained, "variants": variant_rows, "components": components,
              "officialSources": len(source_rows), "embeddedLeadingNotices": len(leading), "limits": graph_limits}
    (repo / (PREFIX + "-evidence.json")).write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8", newline="\n")
    print(json.dumps({"status": record["status"], "officialSources": len(source_rows), "leadingNotices": len(leading),
                      "components": len(components), "variants": [v["summary"] for v in variant_rows]}))


if __name__ == "__main__":
    main()
