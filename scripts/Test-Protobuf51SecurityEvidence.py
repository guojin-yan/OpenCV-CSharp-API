"""Verify retained source, advisories, actual-library probes and non-remediation boundaries."""
import argparse
import copy
import gzip
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import re
import zipfile

spec = importlib.util.spec_from_file_location("protobuf_measure", Path(__file__).with_name("Measure-Protobuf51SecurityEvidence.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
ORIGINAL_LIBRARIES = ["fb9c83d6f22f159162af7d93e48b001314c48ee300e175a185423ecd844c4d0f",
                      "1113fa60ca3949ab815971f3e2bf65069bb1b5897df136b38d0ea87f3058ee5b"]
CASES = [("type_then_payload", 4103), ("payload_then_type", 4103), ("duplicate_type_before_payload", 4106),
         ("duplicate_type_after_payload", 4106), ("payload_then_duplicate_type", 4106), ("type_then_duplicate_payload", 8202),
         ("payload_type_payload", 8202), ("duplicate_payload_before_type", 8202), ("payload_then_64_type_tags", 32902)]


def require(value, message):
    if not value:
        raise ValueError(message)


def unzip(data):
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        names = archive.namelist()
        require(archive.testzip() is None and len(names) == len(set(names)), "ZIP CRC/entry duplication")
        require(all(not n.startswith("/") and not re.search(r"[:\\]|(?:^|/)\.\.(?:/|$)", n) for n in names), "Unsafe ZIP entry")
        return {n: archive.read(n) for n in names}


def apply_hunks(data, patch):
    """Apply exact upstream contexts, allowing vendored line-number offsets only."""
    patch = patch.rstrip("\n") + "\n"
    lines = data.decode().splitlines(keepends=True)
    cursor, output = 0, []
    hunks = re.split(r"^@@[^\n]+\n", patch, flags=re.M)[1:]
    require(bool(hunks), "Missing upstream hunks")
    for hunk in hunks:
        body = hunk.splitlines(keepends=True)
        require(all(l[:1] in (" ", "+", "-") for l in body), "Unsupported upstream hunk")
        before = [l[1:] for l in body if l[:1] in (" ", "-")]
        after = [l[1:] for l in body if l[:1] in (" ", "+")]
        positions = [i for i in range(cursor, len(lines) - len(before) + 1) if lines[i:i + len(before)] == before]
        require(len(positions) == 1, "Upstream patch context differs or is ambiguous")
        start = positions[0]
        output.extend(lines[cursor:start] + after)
        cursor = start + len(before)
    return "".join(output + lines[cursor:]).encode()


def validate(record, repo, resources, artifacts=False):
    require(record["schemaVersion"] == 1 and record["status"] == "library-vulnerability-confirmed-remediation-required"
            and record["openCvVersion"] == "5.1.0" and record["protobufVersion"] == "3.19.1"
            and record["reviewBaseCommit"] == m.BASE and record["upstreamOpenCvCommit"] == m.UPSTREAM
            and record["worktreeChangesIncluded"] is True, "Review identity drift")
    require(record["finding"] == m.FINDING and record["limits"] == m.LIMITS, "False remediation, exploitability or release approval")
    require(record["advisories"] == [{"cve": c, "assessment": m.CLASSIFICATIONS[c]} for c in sorted(m.CLASSIFICATIONS)], "Advisory dispositions drift")
    require(record["sourceInputs"] == [m.file_row(repo / p, p, True) for p in m.TOOLS], "Review tooling drift")
    require(record["references"] == [m.file_row(repo / p, p) for p in m.REFS], "Measured parent binding drift")
    expected_names = [m.PREFIX + "/" + n for n in m.retained_names()]
    require([r["path"] for r in record["retainedFiles"]] == expected_names, "Retained evidence closure drift")
    for row in record["retainedFiles"]:
        data = resources[row["path"]]
        require(len(data) == row["bytes"] and m.sha(data) == row["sha256"], "Retained evidence hash drift: " + row["path"])

    def raw(name):
        return resources[m.PREFIX + "/" + name]

    def document(name):
        return json.loads(raw(name))

    for name, query in [("github-advisories", None),
                        ("osv-java", {"package": {"name": "com.google.protobuf:protobuf-java", "ecosystem": "Maven"}, "version": "3.19.1"}),
                        ("osv-python", {"package": {"name": "protobuf", "ecosystem": "PyPI"}, "version": "3.19.1"})]:
        request = document("api/" + name + "-request.json")
        expected_url = "https://api.github.com/repos/protocolbuffers/protobuf/security-advisories?per_page=100" if query is None else "https://api.osv.dev/v1/query"
        require(request["url"] == expected_url and request["query"] == query and request["sha256"] == m.sha(raw("api/" + name + ".json")), "Advisory request binding drift")
        require(any(k.lower() == "date" for k in request["headers"]), "Snapshot retrieval date missing")
    advisories = document("api/github-advisories.json")
    require(len(advisories) == 7, "Primary advisory snapshot lost entries")
    cpp = {a["cve_id"] for a in advisories if any(v["package"]["ecosystem"] == "c++" for v in a["vulnerabilities"])}
    require(cpp == {"CVE-2022-1941", "CVE-2024-2410"}, "C++ advisory coverage drift")
    cves = {a["cve_id"] for a in advisories}
    for n in ("osv-java", "osv-python"):
        cves.update(alias for a in document("api/" + n + ".json")["vulns"] for alias in a.get("aliases", []) if alias.startswith("CVE-"))
    require(cves == set(m.CLASSIFICATIONS), "Reviewed CVE union drift")
    json_advisory = next(a for a in advisories if a["cve_id"] == "CVE-2024-2410")
    require("4.22.0" in json_advisory["description"] and "4.25.0" in json_advisory["description"], "C++ JSON introduction/fix evidence lost")
    message_advisory = next(a for a in advisories if a["cve_id"] == "CVE-2022-1941")
    require(message_advisory["ghsa_id"] == m.FINDING["ghsa"] and message_advisory["severity"] == "medium"
            and any("3.19.5" in v["patched_versions"] for v in message_advisory["vulnerabilities"]), "MessageSet advisory identity drift")

    sources, binaries = unzip(raw("source-review.zip")), unzip(raw("probe-binaries.zip"))
    require(set(sources) == {"original/" + p for p in m.ORIGINALS} | {"fixed-control/" + p for p in m.TARGETS}, "Source-review closure drift")
    fix = document("api/cve-2022-1941-fix.json")
    require(fix["sha"] == m.FIX and fix["parents"][0]["sha"] == "0a722f1573e629f8c3adc8fd4d298522b667548c", "Upstream fix identity drift")
    selected = {"3rdparty/protobuf/" + f["filename"]: f for f in fix["files"] if not f["filename"].endswith("_unittest.inc")}
    require(set(selected) == set(m.TARGETS), "Upstream production patch scope drift")
    patch = "".join("diff --git a/" + p + " b/" + p + "\n--- a/" + p + "\n+++ b/" + p + "\n" + selected[p]["patch"] + "\n" for p in m.TARGETS)
    require(raw("api/upstream-message-set-fix.patch") == patch.encode(), "Selected upstream patch drift")
    compare = document("api/upstream-3.19.5-compare.json")
    require(any(c["sha"] == m.FIX for c in compare["commits"]), "3.19.5 fix ancestry lost")
    linux = json.loads((repo / m.REFS[2]).read_bytes())
    build = json.loads(linux["producer"]["buildEvidence"]["text"])
    require(build["upstreamCommit"] == m.UPSTREAM, "Linux source revision drift")
    official_linux = {r["path"].split("/opencv-5.1.0/")[-1]: r for r in build["upstreamGitObjects"]}
    official_windows = json.loads(gzip.decompress((repo / "packaging/release/opencv-5.1.0-windows-components/official-sources.json.gz").read_bytes()))
    official_windows = {r["path"]: r for r in official_windows["sources"] if r["origin"] == "opencv"}
    graphs = [json.loads(gzip.decompress((repo / f"packaging/release/opencv-5.1.0-windows-components/{p}-graph.json.gz").read_bytes())) for p in ("full", "mini")]
    for path in m.TARGETS:
        data = sources["original/" + path]
        blob = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
        require(official_linux[path]["sha256"] == official_windows[path]["sha256"] == m.sha(data)
                and official_linux[path]["gitBlob"] == official_windows[path]["gitBlob"] == blob
                and official_windows[path]["commit"] == m.UPSTREAM, "Original source does not match measured official Git blobs")
        bindings = [b for b in graphs[0]["nodes"] if b["path"].lower() == "roots/opencv/" + path.lower()]
        require(len(bindings) == 1 and m.sha(data.replace(b"\n", b"\r\n")) == bindings[0]["sha256"], "Windows compiled source binding drift")
        require(apply_hunks(data, selected[path]["patch"]) == sources["fixed-control/" + path], "Patched control is not the selected upstream fix")
    require(b"3.19.1" in sources["original/3rdparty/protobuf/README.md"]
            and b"#define GOOGLE_PROTOBUF_VERSION 3019001" in sources["original/3rdparty/protobuf/src/google/protobuf/stubs/common.h"], "Vendored version evidence drift")
    for graph in graphs:
        require(not any("/util/" in graph["nodes"][c["source"]]["path"].lower() and "/protobuf/" in graph["nodes"][c["source"]]["path"].lower()
                        for c in graph["compilations"]), "Unexpected Windows JSON utility parser build")
    require(not any("/protobuf/" in graph_node["path"].lower() for graph_node in graphs[1]["nodes"] if graph_node["path"].lower().endswith(".obj")), "Mini protobuf scope drift")
    require(not any("/protobuf/" in p and "/util/" in p for p in build["objects"]), "Unexpected Linux JSON utility parser build")
    windows_lib = next(n for n in graphs[0]["nodes"] if n["path"].lower().endswith("/libprotobuf.lib"))
    linux_lib = next(n for n in build["archives"] if n["path"].endswith("/liblibprotobuf.a"))
    control = document("control-build.json")
    require(control["objects"] == len(control["commands"]) == len(linux_lib["objects"]) == 42, "Control object closure drift")
    require({Path(c["command"][-1]).name + ".o" for c in control["commands"]} == {Path(p).name for p in linux_lib["objects"]}, "Control compiled sources differ")
    for c in control["commands"]:
        require(c["command"][-2] == "-c" and c["command"][-1].startswith("/tmp/opencv51-protobuf-security-control/source/")
                and "-O3" in c["command"] and "-DNDEBUG" in c["command"] and not c["stdout"] and not c["stderr"], "Control compile command/log drift")

    require([r["id"] for r in record["runs"]] == m.RUNS, "Three actual probe runs required")
    require(set(binaries) == {n + ("/probe.exe" if n.startswith("windows") else "/probe") for n in m.RUNS}, "Probe binary closure drift")
    require(raw("probe-source.cpp") == (repo / "tools/ProtobufMessageSetProbe/Program.cpp").read_bytes(), "Executed probe source drift")
    for index, row in enumerate(record["runs"]):
        name = row["id"]
        run = document(name + "/run.json")
        fixed = index == 2
        failures = 0 if fixed else 8
        require(row["record"] == m.PREFIX + "/" + name + "/run.json" and row["expected"] == run["expected"] == ("fixed" if fixed else "unfixed")
                and row["fixedBehaviorFailures"] == failures, "Run expectation drift")
        library = windows_lib if index == 0 else linux_lib if index == 1 else {"sha256": control["librarySha256"], "bytes": run["library"]["bytes"]}
        require(row["library"]["sha256"] == run["library"]["sha256"] == library["sha256"]
                and row["library"]["bytes"] == run["library"]["bytes"] == library["bytes"], "Actual library binding drift")
        require(row["library"]["path"] == "artifacts/opencv-5.1.0-protobuf-security/867f542/libraries/" + name + (".lib" if index == 0 else ".a"), "Library artifact path drift")
        if index < 2:
            require(library["sha256"] == ORIGINAL_LIBRARIES[index], "Original library identity drift")
        require(run["source"]["sha256"] == m.sha(raw("probe-source.cpp")) and run["source"]["bytes"] == len(raw("probe-source.cpp")), "Executed source hash drift")
        require(run["platform"] == ("windows-x64" if index == 0 else "linux-x64") and run["compileExitCode"] == 0
                and run["probeExitCode"] == (0 if fixed else 2) and run["timeoutSeconds"] == 15 and run["inputMaxBytes"] == 32902
                and run["addressSpaceLimitBytes"] == (None if index == 0 else 536870912), "Run exit/limits drift")
        require(run["compiler"]["path"] == run["compileCommand"][0] and re.fullmatch("[a-f0-9]{64}", run["compiler"]["sha256"])
                and run["library"]["path"] in run["compileCommand"] and run["source"]["path"] in run["compileCommand"], "Compile input binding drift")
        for path in [p for p in m.TARGETS if p.endswith(".h")] + ["3rdparty/protobuf/src/google/protobuf/stubs/common.h"]:
            suffix = path.split("3rdparty/protobuf/src/")[-1]
            headers = [h for h in run["headers"] if h["path"].replace("\\", "/").endswith("/" + suffix)]
            prefix = "fixed-control/" if fixed and path in m.TARGETS else "original/"
            require(len(headers) == 1 and headers[0]["sha256"] == m.sha(sources[prefix + path])
                    and headers[0]["bytes"] == len(sources[prefix + path]), "Probe header/source binding drift")
        for f in run["files"]:
            data = raw(name + "/" + re.split(r"[/\\]", f["path"])[-1])
            require(len(data) == f["bytes"] and m.sha(data) == f["sha256"], "Raw run-log binding drift")
        require(len(run["files"]) == 4 and not raw(name + "/probe.stderr.log") and not raw(name + "/compile.stderr.log"), "Missing or unexpected probe logs")
        binary = binaries[name + ("/probe.exe" if index == 0 else "/probe")]
        require(m.sha(binary) == run["binary"]["sha256"] and len(binary) == run["binary"]["bytes"], "Probe binary hash drift")
        probe = document(name + "/probe.stdout.json")
        require(probe == run["probe"] and probe["protobufVersion"] == 3019001 and probe["fixedBehaviorFailures"] == failures
                and len(probe["rows"]) == 18, "Raw probe result drift")
        for i, result in enumerate(probe["rows"]):
            case, size = CASES[i // 2]
            route = "dynamic_array" if i % 2 == 0 else "legacy_coded_stream"
            bad = not fixed and i in (4, 5, 8, 11, 13, 14, 15, 16)
            fields = (64 if i == 16 else 2 if i in (8, 11, 13) else 1) if not fixed else 1
            payload = fields * (32768 if i >= 16 else 4096)
            require(result["case"] == case and result["route"] == route and result["inputBytes"] == size and result["parsed"] is True
                    and result["unknownFields"] == fields and result["payloadBytes"] == payload
                    and result["matchesFixedBehavior"] is (not bad) and result["messageSpaceBytes"] >= payload, "Observed fixed/unfixed behavior drift")
        if artifacts:
            require(m.file_row(repo / row["library"]["path"], row["library"]["path"]) == row["library"], "Actual static library artifact drift")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--require-artifacts", action="store_true")
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    record = json.loads((repo / (m.PREFIX + "-evidence.json")).read_bytes())
    resources = {m.PREFIX + "/" + n: (repo / m.PREFIX / n).read_bytes() for n in m.retained_names()}
    validate(record, repo, resources, args.require_artifacts)
    rejected = 0

    def negative(change):
        nonlocal rejected
        fixture, data = copy.deepcopy(record), dict(resources)
        change(fixture, data)
        try:
            validate(fixture, repo, data)
        except (ValueError, KeyError, StopIteration):
            rejected += 1
            return
        raise ValueError("Security evidence negative fixture accepted")

    def corrupt_json(rec, data, name, change):
        path = m.PREFIX + "/" + name
        document = json.loads(data[path])
        change(document)
        data[path] = (json.dumps(document, indent=2) + "\n").encode()
        row = next(r for r in rec["retainedFiles"] if r["path"] == path)
        row.update(bytes=len(data[path]), sha256=m.sha(data[path]))

    for flag in (k for k, v in m.LIMITS.items() if v is False):
        negative(lambda r, d, flag=flag: r["limits"].update({flag: True}))
    negative(lambda r, d: r["advisories"].pop())
    negative(lambda r, d: r["runs"][0]["library"].update(sha256="0" * 64))
    negative(lambda r, d: r["runs"][2].update(fixedBehaviorFailures=8))
    negative(lambda r, d: r["retainedFiles"].pop())
    negative(lambda r, d: d.update({m.PREFIX + "/api/upstream-message-set-fix.patch": b"discarded patch"}))
    negative(lambda r, d: r["finding"].update(status="remediated"))
    negative(lambda r, d: corrupt_json(r, d, "windows-original/run.json", lambda x: x.update(probeExitCode=0)))
    negative(lambda r, d: corrupt_json(r, d, "linux-fixed-control/run.json", lambda x: x.update(expected="unfixed")))
    negative(lambda r, d: corrupt_json(r, d, "api/github-advisories-request.json", lambda x: x.update(query={"package": "wrong"})))
    negative(lambda r, d: corrupt_json(r, d, "api/cve-2022-1941-fix.json", lambda x: x.update(sha="0" * 40)))
    negative(lambda r, d: corrupt_json(r, d, "control-build.json", lambda x: x.update(objects=41)))
    negative(lambda r, d: corrupt_json(r, d, "api/github-advisories.json", lambda x: x.pop()))
    # Rehash both raw stdout and its embedded receipt: semantic checks must still reject it.
    def falsify_amplification(rec, data, name, fields):
        corrupt_json(rec, data, name + "/probe.stdout.json", lambda x: x["rows"][-2].update(unknownFields=fields))
        stdout = data[m.PREFIX + "/" + name + "/probe.stdout.json"]

        def update_run(run):
            run["probe"] = json.loads(stdout)
            row = next(f for f in run["files"] if f["path"].endswith("probe.stdout.json"))
            row.update(bytes=len(stdout), sha256=m.sha(stdout))

        corrupt_json(rec, data, name + "/run.json", update_run)

    negative(lambda r, d: falsify_amplification(r, d, "linux-original", 1))
    negative(lambda r, d: falsify_amplification(r, d, "linux-fixed-control", 64))
    print("PROTOBUF_51_SECURITY_EVIDENCE_OK original_libraries=2 original_failures=8/8 fixed_control_failures=0 rows=54 negative_fixtures=" + str(rejected)
          + " remediation_required=true artifacts=" + str(args.require_artifacts).lower())


if __name__ == "__main__":
    main()
