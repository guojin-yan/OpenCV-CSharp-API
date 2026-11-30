"""Build and run package-bound NativeAOT consumers on native Linux runners."""

import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

REPOSITORY = "guojin-yan/OpenCV-CSharp-API"
CONTRACT = "packaging/runtime/runtime-hosted-linux-aot-preview.json"
SOURCES = [
    ".github/workflows/linux-native-aot-preview.yml", CONTRACT,
    "packaging/runtime/runtime-hosted-linux-aot-preview.schema.json",
    "scripts/Test-HostedLinux51AotWorkflow.ps1",
    "scripts/HostedLinux51Aot.py", "scripts/Initialize-HostedLinux51Aot.sh",
    "tools/HostedLinuxAotPackageSmoke/Program.cs",
    "tools/HostedLinuxAotPackageSmoke/consumer.csproj.in",
]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path, algorithm="sha256"):
    result = hashlib.new(algorithm)
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def read_json(path):
    return json.loads(Path(path).read_text(encoding="utf-8-sig"))


def save_json(path, data):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def file_record(path, root):
    path = Path(path)
    return {"path": path.relative_to(root).as_posix(), "bytes": path.stat().st_size, "sha256": digest(path)}


def manifest(directory):
    root = Path(directory)
    return [file_record(path, root) for path in sorted(root.rglob("*")) if path.is_file()]


def invoke(arguments, prefix=None, cwd=None, env=None, timeout=600):
    try:
        result = subprocess.run(arguments, cwd=cwd, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, timeout=timeout, check=False)
    except subprocess.TimeoutExpired as error:
        if prefix:
            Path(str(prefix) + ".stdout.log").write_bytes(error.stdout or b"")
            Path(str(prefix) + ".stderr.log").write_bytes(error.stderr or b"")
        raise RuntimeError("Tool exceeded its execution timeout: " + arguments[0]) from error
    if prefix:
        Path(str(prefix) + ".stdout.log").write_bytes(result.stdout)
        Path(str(prefix) + ".stderr.log").write_bytes(result.stderr)
    if result.returncode:
        # These tools receive no authentication token on their command line.
        sys.stderr.write(result.stdout.decode("utf-8", errors="replace")[-5000:])
        sys.stderr.write(result.stderr.decode("utf-8", errors="replace")[-5000:])
        raise RuntimeError(f"Tool failed: {arguments[0]} exit={result.returncode}")
    return result.stdout.decode("utf-8", errors="strict").strip()


class SafeApiRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, message, headers, new_url):
        redirected = super().redirect_request(request, fp, code, message, headers, new_url)
        if urllib.parse.urlsplit(new_url).hostname != urllib.parse.urlsplit(request.full_url).hostname:
            redirected.remove_header("Authorization")
        return redirected


def github(path, destination=None):
    token = os.environ.get("GH_TOKEN", "")
    require(token, "GitHub read token is required for verified artifact downloads.")
    request = urllib.request.Request("https://api.github.com/repos/" + REPOSITORY + "/" + path,
                                     headers={"Authorization": "Bearer " + token,
                                              "Accept": "application/vnd.github+json",
                                              "X-GitHub-Api-Version": "2022-11-28"})
    opener = urllib.request.build_opener(SafeApiRedirect())
    with opener.open(request, timeout=120) as response:
        if destination:
            with Path(destination).open("wb") as stream:
                shutil.copyfileobj(response, stream)
            return None
        return json.load(response)


def selected(repo, architecture, profile):
    contract = read_json(repo / CONTRACT)
    require(contract["status"] == "preview-only" and not contract["publicationAllowed"] and
            not contract["activeIdentityPromoted"] and not contract["crossCompilationAllowed"],
            "NativeAOT contract must remain a native, non-publishable preview.")
    require(profile in contract["profiles"], "Unknown runtime profile.")
    spec = next(item for item in contract["architectures"] if item["name"] == architecture)
    record = read_json(repo / spec["packageEvidence"])
    require(record["status"] == "verified-hosted-preview-only" and record["packageVersion"] == "5.1.0" and
            not record["publicationAllowed"] and not record["activeIdentityPromoted"], "Unverified package input.")
    return contract, spec, record, next(item for item in record["profiles"] if item["name"] == profile)


def extract_package(archive, destination, expected):
    require(digest(archive) == expected["sha256"] and Path(archive).stat().st_size == expected["bytes"],
            "Exact package input bytes drifted.")
    with zipfile.ZipFile(archive) as package:
        require(package.testzip() is None, "Package ZIP CRC failed.")
    shutil.copyfile(archive, destination)


def prepare(args):
    repo = Path(args.repository).resolve()
    output = Path(args.output).resolve()
    require(not output.exists(), "NativeAOT output must be fresh.")
    output.mkdir(parents=True)
    contract, spec, record, profile = selected(repo, args.architecture, args.profile)
    source_commit = invoke(["git", "-C", str(repo), "rev-parse", "HEAD"])
    if not args.local_preflight:
        require(os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("GITHUB_REPOSITORY") == REPOSITORY and
                os.environ.get("GITHUB_SHA") == source_commit, "Expected the native authoritative GitHub checkout.")
    expected_packages = [profile["managedPackage"], profile["runtimePackage"]["file"]]
    feed = output / "feed"
    feed.mkdir()
    downloaded = []
    if args.local_preflight:
        for package in expected_packages:
            extract_package(repo / package["path"], feed / Path(package["path"]).name, package)
    else:
        run_id = record["packageRun"]["id"]
        run = github(f"actions/runs/{run_id}")
        require(run["status"] == "completed" and run["conclusion"] == "success" and
                run["head_sha"] == record["packageSourceCommit"] and
                run["path"] == record["packageRun"]["workflow"], "Actual package run identity drifted.")
        artifacts = github(f"actions/runs/{run_id}/artifacts?per_page=100")
        require(artifacts["total_count"] == len(artifacts["artifacts"]) == 10, "Incomplete original package run.")
        save_json(output / "source-run.json", run)
        save_json(output / "source-artifacts.json", artifacts)
        prefix = "generic-linux-arm64-preview" if args.architecture == "arm64" else "generic-linux-preview"
        for kind, package in zip(("managed", "runtime"), expected_packages):
            name = f"{prefix}-{kind}-{args.profile}"
            expected = next(item for item in record["packageRun"]["artifacts"] if item["name"] == name)
            actual = next(item for item in artifacts["artifacts"] if item["name"] == name)
            require(actual["id"] == expected["id"] and actual["digest"] == expected["githubDigest"] and
                    not actual["expired"], "Original GitHub artifact identity/digest drifted.")
            archive = output / (name + ".zip")
            github(f"actions/artifacts/{actual['id']}/zip", archive)
            require(archive.stat().st_size == expected["archiveBytes"] and digest(archive) == expected["sha256"],
                    "Downloaded artifact digest drifted.")
            with zipfile.ZipFile(archive) as bundle:
                require(bundle.testzip() is None, "Artifact ZIP CRC failed.")
                candidates = [entry for entry in bundle.infolist() if entry.filename.endswith(".nupkg")]
                require(len(candidates) == 1 and Path(candidates[0].filename).name == Path(package["path"]).name,
                        "Artifact package set drifted.")
                target = feed / Path(package["path"]).name
                with bundle.open(candidates[0]) as src, target.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
                require(target.stat().st_size == package["bytes"] and digest(target) == package["sha256"],
                        "Artifact contains different package bytes.")
            downloaded.append({"id": actual["id"], "name": name, "sha256": digest(archive), "githubDigest": actual["digest"]})
            archive.unlink()  # Original archives remain in the separately retained package chain.
    kit = output / "producer-kit"
    kit.mkdir()
    for source, name in [("tools/HostedLinuxAotPackageSmoke/Program.cs", "Program.cs"),
                         ("tools/HostedLinuxAotPackageSmoke/consumer.csproj.in", "consumer.csproj.in"),
                         ("scripts/HostedLinux51Aot.py", "HostedLinux51Aot.py"),
                         ("scripts/Initialize-HostedLinux51Aot.sh", "Initialize-HostedLinux51Aot.sh")]:
        shutil.copyfile(repo / source, kit / name)
    save_json(kit / "contract.json", contract)
    package_id = "JYPPX.OpenCV.runtime.linux-" + args.architecture + ".preview" + (".mini" if args.profile == "mini" else "")
    inputs = {
        "schemaVersion": 1, "architecture": args.architecture, "profile": args.profile,
        "hosted": not args.local_preflight, "sourceCommit": source_commit,
        "runId": os.environ.get("GITHUB_RUN_ID", "local-preflight"),
        "packageRunId": record["packageRun"]["id"], "packageSourceCommit": record["packageSourceCommit"],
        "packageEvidence": file_record(repo / spec["packageEvidence"], repo), "runtimePackageId": package_id,
        "managedPackage": {**expected_packages[0], "name": Path(expected_packages[0]["path"]).name},
        "runtimePackage": {**expected_packages[1], "name": Path(expected_packages[1]["path"]).name},
        "nativeFiles": profile["runtimePackage"]["nativeFiles"], "artifactDownloads": downloaded,
        "sourceInputs": [file_record(repo / path, repo) for path in sorted(SOURCES)],
    }
    save_json(output / "inputs.json", inputs)
    save_json(kit / "inputs.json", inputs)
    print(f"HOSTED_LINUX_AOT_INPUTS_OK architecture={args.architecture} profile={args.profile} package_run={inputs['packageRunId']}")


def os_release():
    return dict(line.strip().split("=", 1) for line in Path("/etc/os-release").read_text().splitlines() if "=" in line)


def check_loader_environment():
    require(not any(re.match(r"^(OPENCV_|OpenCvSharp|LD_LIBRARY_PATH$|LD_PRELOAD$|LD_AUDIT$)", key) for key in os.environ),
            "Native loader overrides are forbidden.")


def elf_evidence(path, spec, ceilings):
    header = invoke(["readelf", "-hW", str(path)])
    machine = "AArch64" if spec["name"] == "arm64" else "Advanced Micro Devices X86-64"
    require(re.search(r"Class:\s+ELF64", header) and re.search(r"Machine:\s+" + re.escape(machine), header),
            "ELF is not the expected native architecture: " + path.name)
    dynamic = invoke(["readelf", "-dW", str(path)])
    needed = re.findall(r"\(NEEDED\).*?\[([^]]+)\]", dynamic)
    ldd = invoke(["ldd", str(path)])
    require(not re.search(r"not found|Error loading|Error relocating", ldd), "Missing ELF dependency: " + path.name)
    versions = invoke(["readelf", "--version-info", "-W", str(path)])
    maxima = {}
    for prefix, ceiling in ceilings.items():
        required = re.findall(r"\b" + prefix + r"_(\d+\.\d+(?:\.\d+)?)\b", versions)
        if required:
            highest = max(required, key=lambda value: tuple(map(int, value.split("."))))
            require(tuple(map(int, highest.split("."))) <= tuple(map(int, ceiling.split("."))), "ELF symbol ceiling exceeded.")
            maxima[prefix] = highest
    return {"machine": "AArch64" if spec["name"] == "arm64" else "X86-64", "needed": needed, "symbolMaxima": maxima,
            "rpaths": re.findall(r"\((?:RPATH|RUNPATH)\).*?\[([^]]+)\]", dynamic),
            "sonames": re.findall(r"\(SONAME\).*?\[([^]]+)\]", dynamic)}


def build(args):
    kit = Path(args.kit).resolve()
    output = Path(args.output).resolve()
    inputs = read_json(kit / "inputs.json")
    contract = read_json(kit / "contract.json")
    spec = next(item for item in contract["architectures"] if item["name"] == inputs["architecture"])
    require(platform.machine() == spec["uname"] and invoke(["getconf", "GNU_LIBC_VERSION"]) == "glibc 2.35",
            "Native Ubuntu 22.04 producer is required; cross compilation is forbidden.")
    system = os_release()
    require(system["ID"].strip('"') == "ubuntu" and system["VERSION_ID"].strip('"') == "22.04", "Unexpected producer distribution.")
    check_loader_environment()
    output.mkdir(parents=True, exist_ok=False)
    work = Path("/aot-work")
    work.mkdir(exist_ok=False)
    env = {**os.environ, "DOTNET_ROOT": "/opt/dotnet", "DOTNET_CLI_TELEMETRY_OPTOUT": "1",
           "DOTNET_SKIP_FIRST_TIME_EXPERIENCE": "1", "DOTNET_PROCESSOR_COUNT": "2", "NUGET_PACKAGES": str(work / "nuget")}
    dotnet = "/opt/dotnet/dotnet"
    require(invoke([dotnet, "--version"], env=env) == contract["sdkVersion"], "Unexpected AOT SDK.")
    project = (kit / "consumer.csproj.in").read_text().replace("__RID__", spec["rid"]).replace("__RUNTIME_PACKAGE__", inputs["runtimePackageId"])
    (work / "Consumer.csproj").write_text(project)
    shutil.copyfile(kit / "Program.cs", work / "Program.cs")
    config = '''<configuration>
  <packageSources><clear/><add key="local" value="/feed"/><add key="nuget" value="https://api.nuget.org/v3/index.json"/></packageSources>
  <packageSourceMapping><packageSource key="local"><package pattern="JYPPX.*"/></packageSource><packageSource key="nuget"><package pattern="Microsoft.*"/><package pattern="runtime.*"/><package pattern="System.*"/></packageSource></packageSourceMapping>
</configuration>
'''
    (work / "NuGet.Config").write_text(config)
    save_json(work / "global.json", {"sdk": {"version": contract["sdkVersion"], "rollForward": "disable"}})
    for key in ("managedPackage", "runtimePackage"):
        package = inputs[key]
        require(digest(Path("/feed") / package["name"]) == package["sha256"], "AOT feed package drifted.")
    invoke([dotnet, "restore", "Consumer.csproj", "--configfile", "NuGet.Config", "--no-cache"], output / "restore", work, env)
    assets = read_json(work / "obj/project.assets.json")
    for package_id in ("Microsoft.DotNet.ILCompiler", "runtime." + spec["rid"] + ".Microsoft.DotNet.ILCompiler", "Microsoft.NET.ILLink.Tasks"):
        require(package_id + "/" + contract["runtimeFrameworkVersion"] in assets["libraries"], "AOT compiler/linker version drifted.")
    publish = output / "publish"
    invoke([dotnet, "publish", "Consumer.csproj", "--no-restore", "-c", "Release", "-o", str(publish)], output / "publish", work, env)
    logs = "\n".join(path.read_text() for path in output.glob("*.log"))
    require(not re.search(r"\bwarning\s+(?:IL|NU|CS|NETSDK)\d+\s*:", logs, re.I), "AOT restore/publish emitted an unreviewed warning.")
    require((publish / "HostedLinuxAotConsumer").is_file() and not list(publish.glob("*.dll")), "AOT executable or managed DLL boundary failed.")
    expected = {item["name"]: item for item in inputs["nativeFiles"]}
    require({path.name for path in publish.glob("*.so*")} == set(expected), "Published native closure drifted.")
    canonical = []
    for name, item in expected.items():
        path = publish / name
        require(path.stat().st_size == item["bytes"] and digest(path) == item["sha256"], "Published native file differs from the actual package.")
        if name == "libJYPPX.OpenCV.Native.so" or name.endswith(".so.5.1.0"):
            measured = elf_evidence(path, spec, contract["requiredSymbolMaxima"])
            require(measured["rpaths"] == ["$ORIGIN"], "Native package loader path drifted.")
            canonical.append({"name": name, **measured})
    executable = elf_evidence(publish / "HostedLinuxAotConsumer", spec, contract["requiredSymbolMaxima"])
    require(not any(re.search(r"coreclr|hostfxr|clrjit", name, re.I) for name in executable["needed"]), "AOT executable requires an external CLR.")
    cache_packages = []
    for path in sorted((work / "nuget").rglob("*.nupkg")):
        cache_packages.append({**file_record(path, work / "nuget"), "sha512": digest(path, "sha512")})
    for key in ("managedPackage", "runtimePackage"):
        matches = [item for item in cache_packages if Path(item["path"]).name.lower() == inputs[key]["name"].lower()]
        require(len(matches) == 1 and matches[0]["sha256"] == inputs[key]["sha256"], "NuGet restored different package bytes.")
    for name in ("Consumer.csproj", "NuGet.Config", "global.json"):
        shutil.copyfile(work / name, output / name)
    shutil.copyfile(work / "obj/project.assets.json", output / "project.assets.json")
    save_json(output / "producer.json", {
        "schemaVersion": 1, "architecture": spec["name"], "uname": platform.machine(), "libc": "glibc 2.35",
        "sdkVersion": contract["sdkVersion"], "runtimeFrameworkVersion": contract["runtimeFrameworkVersion"],
        "targetFramework": "net10.0", "runtimeIdentifier": spec["rid"], "profile": inputs["profile"],
        "sourceCommit": inputs["sourceCommit"], "packageRunId": inputs["packageRunId"],
        "publishAot": True, "publishTrimmed": True, "trimMode": "partial", "publishSingleFile": True,
        "selfContained": True, "nugetAuditEnabled": True, "nu1903TreatedAsError": True,
        "warningCount": 0, "freshProjectAndCache": True, "packageArchives": cache_packages,
        "publishedFiles": manifest(publish), "nativeElf": canonical, "executableElf": executable,
        "clang": invoke(["clang", "--version"]),
    })
    print(f"HOSTED_LINUX_AOT_PUBLISH_OK architecture={spec['name']} profile={inputs['profile']} warnings=0")


def consume(args):
    kit = Path(args.kit).resolve()
    output = Path(args.output).resolve()
    contract = read_json(kit / "contract.json")
    inputs = read_json(kit / "inputs.json")
    producer = read_json(kit / "producer.json")
    spec = next(item for item in contract["architectures"] if item["name"] == inputs["architecture"])
    system = {key: value.strip('"') for key, value in os_release().items()}
    distro = next(item for item in contract["consumers"] if item["distro"] == system["ID"])
    require((system["VERSION_ID"] == distro["version"] or system["VERSION_ID"].startswith(distro["version"] + ".")) and
            invoke(["getconf", "GNU_LIBC_VERSION"]) == distro["libc"] and platform.machine() == spec["uname"], "Unexpected actual AOT consumer userspace.")
    check_loader_environment()
    for name in ("dotnet", "pwsh", "gcc", "g++", "clang", "clang++", "cc", "c++", "cmake", "ninja"):
        require(shutil.which(name) is None, "Unexpected SDK/compiler in independent consumer: " + name)
    for name in ("/producer", "/aot-work", "/repo", "/repo-input", "/workspace", "/opt/dotnet", "/opt/powershell"):
        require(not Path(name).exists(), "Producer path is mounted in the independent consumer.")
    require(manifest(kit / "publish") == producer["publishedFiles"], "Consumer input differs from the exact AOT publish directory.")
    application = Path("/consumer/application")
    shutil.copytree(kit / "publish", application)
    require(manifest(application) == producer["publishedFiles"], "Copied AOT application bytes drifted.")
    output.mkdir(parents=True, exist_ok=True)
    stdout = invoke([str(application / "HostedLinuxAotConsumer"), inputs["profile"], str(output), spec["name"]], output / "execute", timeout=120)
    stderr = (output / "execute.stderr.log").read_text()
    warning = r"\[ WARN:0@\d+(?:\.\d+)?\] global net_impl_backend\.cpp:\d+ setPreferableTarget Targets are not supported by the new graph engine for now"
    require(not stderr if inputs["profile"] == "mini" else all(re.fullmatch(warning, line) for line in stderr.splitlines()) and len(stderr.splitlines()) <= 1,
            "Unreviewed AOT consumer stderr.")
    require(stdout.splitlines()[-1] == "HOSTED_LINUX_AOT_SMOKE_OK", "AOT executable did not finish its native smoke.")
    fields = {}
    loaded = []
    for line in stdout.splitlines():
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        if key == "nativeLoaded":
            loaded.append(value)
        else:
            require(key not in fields, "Duplicate AOT result field.")
            fields[key] = value
    expected = {"profile": inputs["profile"], "architecture": "Arm64" if spec["name"] == "arm64" else "X64",
                "openCvVersion": "5.1.0", "managedPackageVersion": "5.1.0", "nativeAbi": "1",
                "runtimeVersion": "10.0.15", "dynamicCodeSupported": "false", "dynamicCodeCompiled": "false",
                "externalClrLoaded": "false", "pngPixelsExact": "true", "pngBytes": "71",
                "videoFrames": "3", "videoEof": "true", "videoBackend": "CV_MJPEG",
                "dnn": "OpenCV-CPU-identity-values-exact" if inputs["profile"] == "full" else "entrypoint-absent",
                "dnnInferenceCount": "2" if inputs["profile"] == "full" else "0"}
    require(all(fields.get(key) == value for key, value in expected.items()), "Actual NativeAOT smoke result drifted.")
    require(len(set(loaded)) == (18 if inputs["profile"] == "full" else 7) and int(fields["videoMaxError"]) <= 5,
            "Actual loaded module closure or MJPG pixel check failed.")
    require(digest(output / "three-frames.avi") == fields["videoSha256"], "Actual video artifact hash drifted.")
    save_json(output / "consumer.json", {
        "schemaVersion": 1, "status": "verified-preview-only", "architecture": spec["name"], "uname": platform.machine(),
        "profile": inputs["profile"], "distro": system["ID"], "distroVersion": system["VERSION_ID"], "libc": distro["libc"],
        "dotnetAbsent": True, "compilerAbsent": True, "producerPathsAbsent": True, "loaderOverridesAbsent": True,
        "publishedFiles": manifest(application), "stdout": file_record(output / "execute.stdout.log", output),
        "stderr": file_record(output / "execute.stderr.log", output), "video": file_record(output / "three-frames.avi", output),
        "results": fields, "loadedNativeFiles": [Path(name).name for name in loaded], "exitCode": 0,
    })
    print(f"HOSTED_LINUX_AOT_CONSUMER_OK architecture={spec['name']} profile={inputs['profile']} distro={system['ID']} dotnet=false jit=false")


def docker_identity(name):
    container = json.loads(invoke(["docker", "inspect", name]))[0]
    image = json.loads(invoke(["docker", "image", "inspect", container["Image"]]))[0]
    return {"image": container["Config"]["Image"], "imageId": container["Image"], "imageArchitecture": image["Architecture"],
            "imageOs": image["Os"], "oomKilled": container["State"]["OOMKilled"],
            "networks": sorted(container["NetworkSettings"]["Networks"]),
            "mounts": [{"source": item["Source"], "destination": item["Destination"], "writable": item["RW"], "type": item["Type"]}
                       for item in container["Mounts"]]}


def host(args):
    root = Path(args.output).resolve()
    inputs = read_json(root / "inputs.json")
    contract = read_json(root / "producer-kit/contract.json")
    spec = next(item for item in contract["architectures"] if item["name"] == inputs["architecture"])
    require(platform.system() == "Linux" and platform.machine() == spec["uname"] and os.environ.get("RUNNER_ARCH") == spec["runnerArch"],
            "AOT requires a matching native Linux runner; emulation/cross compilation is forbidden.")
    check_loader_environment()
    containers = []
    identities = []
    suffix = str(os.getpid())
    try:
        producer_name = "opencv-aot-producer-" + inputs["architecture"] + "-" + inputs["profile"] + "-" + suffix
        containers.append(producer_name)
        invoke(["docker", "run", "--name", producer_name, "--platform", spec["dockerPlatform"], "--cpus", "2", "--memory", "6g", "-d",
                "--mount", f"type=bind,source={root / 'producer-kit'},target=/kit,readonly",
                "--mount", f"type=bind,source={root / 'feed'},target=/feed,readonly",
                "--mount", f"type=bind,source={root},target=/output", contract["producerImage"], "sleep", "infinity"])
        invoke(["docker", "exec", producer_name, "bash", "/kit/Initialize-HostedLinux51Aot.sh", "producer", spec["name"]], root / "producer-bootstrap", timeout=900)
        invoke(["docker", "exec", producer_name, "python3", "/kit/HostedLinux51Aot.py", "build", "--kit", "/kit", "--output", "/output/build"],
               root / "producer-build", timeout=900)
        identity = docker_identity(producer_name)
        require(not identity["oomKilled"] and identity["imageArchitecture"] == spec["dockerPlatform"].split("/")[1], "Producer is not native or was OOM-killed.")
        identities.append({"role": "producer", **identity})
        producer = read_json(root / "build/producer.json")
        kit = root / "consumer-kit"
        kit.mkdir(exist_ok=False)
        for name in ("contract.json", "inputs.json", "HostedLinux51Aot.py", "Initialize-HostedLinux51Aot.sh"):
            shutil.copyfile(root / "producer-kit" / name, kit / name)
        shutil.copyfile(root / "build/producer.json", kit / "producer.json")
        shutil.copytree(root / "build/publish", kit / "publish")
        (root / "consumers").mkdir()
        for consumer in contract["consumers"]:
            distro = consumer["distro"]
            name = "opencv-aot-" + distro + "-" + spec["name"] + "-" + inputs["profile"] + "-" + suffix
            containers.append(name)
            output = root / "consumers" / distro
            output.mkdir()
            invoke(["docker", "run", "--name", name, "--platform", spec["dockerPlatform"], "--cpus", "2", "--memory", "2g", "-d",
                    "--mount", f"type=bind,source={kit},target=/kit,readonly", "--mount", f"type=bind,source={output},target=/results",
                    consumer["image"], "sleep", "infinity"])
            invoke(["docker", "exec", name, "bash", "/kit/Initialize-HostedLinux51Aot.sh", "consumer", spec["name"]], output / "bootstrap", timeout=600)
            invoke(["docker", "network", "disconnect", "bridge", name])
            invoke(["docker", "exec", name, "python3", "/kit/HostedLinux51Aot.py", "consume", "--kit", "/kit", "--output", "/results"], output / "invocation", timeout=180)
            identity = docker_identity(name)
            require(not identity["oomKilled"] and not identity["networks"] and
                    identity["imageArchitecture"] == spec["dockerPlatform"].split("/")[1], "Consumer architecture/network isolation drifted.")
            identities.append({"role": "consumer", "distro": distro, **identity})
            print(f"HOSTED_LINUX_AOT_RUN_OK architecture={spec['name']} profile={inputs['profile']} distro={distro}", flush=True)
        save_json(root / "execution.json", {"schemaVersion": 1, "status": "verified-preview-only", "hosted": inputs["hosted"],
                  "runId": inputs["runId"], "sourceCommit": inputs["sourceCommit"], "runnerArch": os.environ["RUNNER_ARCH"],
                  "architecture": spec["name"], "profile": inputs["profile"], "nativeExecutions": len(contract["consumers"]),
                  "publicationAllowed": False, "activeIdentityPromoted": False, "containers": identities})
    finally:
        for name in reversed(containers):
            subprocess.run(["docker", "stop", "--time", "5", name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    print(f"HOSTED_LINUX_AOT_COMPLETE architecture={spec['name']} profile={inputs['profile']} executions=3 publication=false")


def main():
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    prep = subparsers.add_parser("prepare")
    prep.add_argument("--repository", required=True)
    prep.add_argument("--output", required=True)
    prep.add_argument("--architecture", choices=("x64", "arm64"), required=True)
    prep.add_argument("--profile", choices=("full", "mini"), required=True)
    prep.add_argument("--local-preflight", action="store_true")
    orchestrate = subparsers.add_parser("host")
    orchestrate.add_argument("--output", required=True)
    for name in ("build", "consume"):
        child = subparsers.add_parser(name)
        child.add_argument("--kit", required=True)
        child.add_argument("--output", required=True)
    args = parser.parse_args()
    {"prepare": prepare, "host": host, "build": build, "consume": consume}[args.command](args)


if __name__ == "__main__":
    main()
