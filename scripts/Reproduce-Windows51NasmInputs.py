"""Reproduce retained Windows JPEG assembly objects with pinned NASM 2.16.01.

Only the four-byte COFF timestamp is normalized for comparison. The original
source argument is preserved so NASM emits the same source-name auxiliary symbol.
Original package/object bytes stay intact. Reproduction runs on a POSIX host.
"""
import argparse
import hashlib
import json
import ntpath
import os
from pathlib import Path
import re
import shlex
import struct
import subprocess
import xml.etree.ElementTree as ET
import zipfile

UPSTREAM = "e4f78fbcf1a773fbed69e14500e8b734963eb585"
NASM_COMMIT = "d41598b3359d39c14e80f56bd8c3749f1d097932"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def normalized(data):
    require(len(data) >= 20 and struct.unpack_from("<H", data)[0] == 0x8664, "AMD64 COFF object required")
    return data[:4] + b"\0" * 4 + data[8:]


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--run-root", type=Path, required=True)
    cli.add_argument("--opencv-source", type=Path, required=True)
    cli.add_argument("--nasm", type=Path, required=True)
    cli.add_argument("--nasm-source-record", type=Path, required=True)
    cli.add_argument("--output", type=Path, required=True)
    args = cli.parse_args()
    require(os.name == "posix", "Use a POSIX host for the preserved Windows-path reproduction layout")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    require(not (output / "reproduction.json").exists(), "Use a fresh NASM reproduction directory")
    source_record = json.loads(args.nasm_source_record.read_bytes())
    require(source_record["commit"] == NASM_COMMIT and source_record["tag"] == "nasm-2.16.01", "Pinned NASM source record required")
    archive = args.nasm_source_record.parent / "nasm-2.16.01-source.tar.gz"
    require(archive.stat().st_size == source_record["bytes"] and sha(archive.read_bytes()) == source_record["sha256"],
            "Pinned NASM source archive bytes differ")
    require(source_record["localBuild"]["tool"]["sha256"] == sha(args.nasm.read_bytes()) and
            source_record["localBuild"]["tool"]["bytes"] == args.nasm.stat().st_size, "Locally built NASM binary differs")
    version = subprocess.check_output([str(args.nasm), "-v"]).decode().strip()
    require(version.startswith("NASM version 2.16.01 "), "NASM 2.16.01 required")
    source_repo = args.opencv_source.resolve()
    git_base = ["git", "-c", "safe.directory=" + str(source_repo), "-C", str(source_repo)]
    def git(*command):
        return subprocess.check_output(git_base + list(command))
    tree = git("ls-tree", "-r", "--name-only", UPSTREAM).decode().splitlines()
    canonical = {name.casefold(): name for name in tree}
    require(len(canonical) == len(tree), "Case-colliding official source paths")
    source_files = {}
    def materialize(relative):
        require(relative.casefold() in canonical, "Assembler input absent from official source")
        relative = canonical[relative.casefold()]
        require(relative.startswith("3rdparty/libjpeg-turbo/simd/"), "Assembler input escaped vendored JPEG source")
        if relative not in source_files:
            data = git("show", UPSTREAM + ":" + relative)
            path = output / "source" / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            oid = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
            source_files[relative] = {"path": relative, "bytes": len(data), "sha256": sha(data), "gitBlob": oid}
        return relative
    ns = {"m": "http://schemas.microsoft.com/developer/msbuild/2003"}
    results = []
    for profile in ("full", "mini"):
        directory = args.run_root / "artifacts" / f"windows-x64-51-input-producer-{profile}"
        manifest_path = directory / "build-inputs/manifest.json"
        manifest = json.loads(manifest_path.read_bytes())
        originals = {ntpath.normpath(f["originalPath"]).casefold(): f for f in manifest["files"]}
        source_root = ntpath.normpath(manifest["roots"]["opencv"]).casefold().rstrip("\\") + "\\"
        hosted = output / "hosted-layout"
        hosted.mkdir(exist_ok=True)
        original_root = Path(manifest["roots"]["opencv"].replace("\\", "/"))
        require(not original_root.is_absolute() and ".." not in original_root.parts and str(original_root).startswith("D:/a/_temp/"),
                "Unexpected original hosted source layout")
        alias = hosted / original_root
        alias.parent.mkdir(parents=True, exist_ok=True)
        if not alias.exists():
            alias.symlink_to(output / "source", target_is_directory=True)
        def relative_source(path):
            path = ntpath.normpath(path)
            require(path.casefold().startswith(source_root), "Assembler rule input escaped official source root")
            return materialize(path[len(source_root):].replace("\\", "/"))
        with zipfile.ZipFile(directory / "build-inputs/msvc-build-inputs.zip") as bundle:
            names = {name.casefold(): name for name in bundle.namelist()}
            project = "roots/build/3rdparty/libjpeg-turbo/simd/simd-objs.vcxproj"
            project_data = bundle.read(names[project])
            root = ET.fromstring(project_data)
            asm_paths = {f["path"].casefold() for f in manifest["files"] if f["path"].lower().endswith(".asm.obj")}
            profile_rows = []
            for rule in root.findall(".//m:CustomBuild", ns):
                def release(tag):
                    rows = [r for r in rule.findall("m:" + tag, ns) if r.get("Condition") == "'$(Configuration)|$(Platform)'=='Release|x64'"]
                    require(len(rows) == 1 and rows[0].text, "Missing/ambiguous Release assembler rule")
                    return rows[0].text
                if not release("Outputs").lower().endswith(".asm.obj"):
                    continue
                command = release("Command").replace("\r", "")
                lines = [line for line in command.splitlines() if "nasm.exe " in line]
                require(len(lines) == 1, "Expected one declared NASM invocation")
                match = re.fullmatch(r'C:\\Strawberry\\c\\bin\\nasm\.exe -fwin64 -DWIN64 -D__x86_64__ -I"([^"\r\n]+)" -I"([^"\r\n]+)" (\S+\.asm) -o(\S+\.asm\.obj)', lines[0])
                require(match, "Unexpected NASM command/flags")
                declared_output = ntpath.normpath(release("Outputs").replace("$(Configuration)", "Release"))
                require(ntpath.normpath(match[4].replace("$(Configuration)", "Release")).casefold() == declared_output.casefold(),
                        "Assembler output declaration differs from command")
                require(declared_output.casefold() in originals, "Declared assembler object not retained")
                entry = originals[declared_output.casefold()]
                source = relative_source(match[3])
                declarations = release("AdditionalInputs").split(";")
                require(declarations[-1] == "%(AdditionalInputs)", "Unexpected assembler dependency inheritance")
                declared = sorted({relative_source(p) for p in declarations[:-1]})
                require(source in declared, "Assembler primary source omitted from declared inputs")
                includes = []
                for path in match.groups()[:2]:
                    normalized_path = ntpath.normpath(path)
                    require(normalized_path.casefold().startswith(source_root), "Assembler include directory escaped vendored source")
                    relative = normalized_path[len(source_root):].replace("\\", "/")
                    require(relative.casefold() in ("3rdparty/libjpeg-turbo/simd/nasm", "3rdparty/libjpeg-turbo/simd/x86_64"),
                            "Unexpected assembler include directory")
                    includes.append(path)
                original = bundle.read(names[entry["path"].casefold()])
                require(len(original) == entry["bytes"] and sha(original) == entry["sha256"], "Original assembler object bytes differ")
                target = output / profile / Path(entry["path"]).name
                target.parent.mkdir(parents=True, exist_ok=True)
                flags = ["-fwin64", "-DWIN64", "-D__x86_64__"] + ["-I" + p for p in includes]
                args_compile = [str(args.nasm)] + flags + [match[3], "-o" + str(target)]
                compilation = subprocess.run(args_compile, cwd=hosted, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
                require(not compilation.stdout and not compilation.stderr, "NASM reproduction emitted diagnostics")
                rebuilt = target.read_bytes()
                require(normalized(rebuilt) == normalized(original),
                        "Assembler reproduction differs outside COFF timestamp: " + source)
                dependencies = subprocess.check_output([str(args.nasm)] + flags + ["-M", "-MT", "probe", match[3]], cwd=hosted).decode()
                dependency_match = re.fullmatch(r"probe\s*:\s*(.*)", dependencies, re.S)
                require(dependency_match, "Unexpected NASM dependency output")
                observed = []
                for path in shlex.split(dependency_match[1].replace("\\\n", " ")):
                    relative = relative_source(path)
                    require(relative in declared, "Observed NASM dependency omitted from retained build rule")
                    observed.append(relative)
                observed = sorted(set(observed))
                require(source in observed, "NASM dependency output omitted primary source")
                profile_rows.append({"object": entry["path"], "bytes": len(original), "sha256": sha(original),
                                     "source": source, "declaredInputs": declared, "observedInputs": observed,
                                     "originalTimestamp": struct.unpack_from("<I", original, 4)[0],
                                     "reproducedTimestamp": struct.unpack_from("<I", rebuilt, 4)[0],
                                     "reproducedSha256": sha(rebuilt), "normalizedSha256": sha(normalized(rebuilt)), "timestampOnlyDifferenceVerified": True,
                                     "command": lines[0], "reproductionArguments": args_compile,
                                     "dependencyOutput": dependencies})
            require(len(profile_rows) == 27 and {r["object"].casefold() for r in profile_rows} == asm_paths,
                    "Complete retained assembler object set differs from build rules")
            results.append({"profile": profile, "manifestSha256": sha(manifest_path.read_bytes()),
                            "project": {"path": project, "bytes": len(project_data), "sha256": sha(project_data)},
                            "objects": sorted(profile_rows, key=lambda row: row["object"].casefold())})
    record = {"schemaVersion": 1, "kind": "windows-51-nasm-input-reproduction", "upstreamCommit": UPSTREAM,
              "tool": {"version": version, "bytes": args.nasm.stat().st_size, "sha256": sha(args.nasm.read_bytes()), "source": source_record},
              "execution": "local-nasm-win64-coff-reproduction", "timestampNormalization": {"offset": 4, "bytes": 4, "replacement": "00000000"},
              "sourceFiles": sorted(source_files.values(), key=lambda row: row["path"]), "variants": results,
              "originalObjectsModified": False, "originalPackagesModified": False, "publicationAllowed": False}
    (output / "reproduction.json").write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8", newline="\n")
    print(json.dumps({"status": "timestamp-only-reproduction-verified", "objects": sum(len(v["objects"]) for v in results),
                      "officialSourceFiles": len(source_files), "toolVersion": version}), flush=True)


if __name__ == "__main__":
    main()
