#!/usr/bin/env python3
"""Validate promotion/close lifecycle across two real Bluesim DAM workers."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time


SHORT_TOKENS = 9
FOURTH_TOKENS = 545
FAILURE = re.compile(r"\b(?:FAIL|FATAL|TIMEOUT)\b|^Error:", re.MULTILINE)


def evidence(worker_logs, report, expected_fourth_tokens):
    """Check observable behavior; expected values are literals, not DUT helpers."""
    source, destination = worker_logs
    assert not FAILURE.search(source + destination), "worker log contains fatal marker"

    assert re.findall(r"LIFECYCLE_LOCATION runtime_x=(\d+) runtime_y=0 router_x=(\d+) router_y=0", source) == [("0", "4")]
    assert re.findall(r"LIFECYCLE_LOCATION runtime_x=(\d+) runtime_y=0 router_x=(\d+) router_y=0", destination) == [("5", "5")]
    assert len(re.findall(r"LIFECYCLE_CAPACITY private_banks=3 data_vcs=4 control_classes=3 control_depth=2 physical_ports=22 lanes=110", source)) == 1
    assert len(re.findall(r"LIFECYCLE_CAPACITY private_banks=3 data_vcs=4 control_classes=3 control_depth=2 physical_ports=22 lanes=110", destination)) == 1

    assert sorted(map(int, re.findall(r"LIFECYCLE_SOURCE_RESPONSE stream=(\d+)", source))) == [0, 1, 2, 3]
    requests = [(int(s), int(p), int(n)) for s, p, n in re.findall(
        r"LIFECYCLE_REQUEST stream=(\d+) target_port=(\d+) count=(\d+)", destination)]
    assert requests == [(0, 1, 1), (1, 2, 1), (2, 3, 1), (3, 0, 1)], requests

    records = {stream: [] for stream in range(4)}
    for stream, sequence, kind, cycle in re.findall(
            r"LIFECYCLE_RECEIVE stream=(\d+) sequence=(\d+) kind=(data|end) cycle=(\d+)", destination):
        records[int(stream)].append((int(sequence), kind, int(cycle)))
    for stream in range(4):
        total = expected_fourth_tokens if stream == 3 else SHORT_TOKENS
        assert [sequence for sequence, _, _ in records[stream]] == list(range(total)), (
            f"stream {stream} lost or reordered")
        assert [kind for _, kind, _ in records[stream][:-1]] == ["data"] * (total - 1)
        assert records[stream][-1][1] == "end", f"stream {stream} missing single outer end"

    summaries = {}
    for stream, e2e, private, requests_count, received, ends in re.findall(
            r"LIFECYCLE_STREAM stream=(\d+) e2e=(\d+) private=(\d+) requests=(\d+) received=(\d+) ends=(\d+)",
            destination):
        summaries[int(stream)] = tuple(map(int, (e2e, private, requests_count, received, ends)))
    assert set(summaries) == {0, 1, 2, 3}, "missing stream mode summaries"
    for stream in range(3):
        assert summaries[stream] == (0, SHORT_TOKENS, 1, SHORT_TOKENS, 1)
    e2e, private, request_count, received_count, end_count = summaries[3]
    assert e2e > 0, "fourth stream never delivered real E2E data"
    assert private >= 33, "final 32 numbered tokens plus end were not private"
    assert e2e + private == expected_fourth_tokens
    assert (request_count, received_count, end_count) == (1, expected_fourth_tokens, 1)

    tail = re.findall(r"LIFECYCLE_TAIL stream=3 first=512 last=543 count=32 span=(\d+)", destination)
    assert tail == ["31"], f"private steady tail did not sustain one token/cycle: {tail}"
    assert len(re.findall(r"LIFECYCLE_LOCAL_DONE role=source endpoints_idle=1", source)) == 1
    assert len(re.findall(r"LIFECYCLE_LOCAL_DONE role=destination endpoints_idle=1", destination)) == 1

    assert report["grid"] == [2, 1] and report["grid_n"] == 2
    assert report["transport_mode"] == 1
    assert report["channel_depth"] == 1 and report["host_ticks_per_cycle"] == 2
    assert report["boundary_transfers"] > 0
    assert report["global_done_cycle"] < report["simulated_cycles"] <= 4000
    assert report["observed_quiet_cycles"] >= 8
    assert [node["x_offset"] for node in report["nodes"]] == [0, 5]
    assert all(node["location_acknowledged"] for node in report["nodes"])
    assert all(node["last_status"] & 2 and not node["last_status"] & 4 for node in report["nodes"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path, required=True)
    parser.add_argument("--bsc-contrib", type=Path, required=True)
    parser.add_argument("--target-dir", type=Path, default=Path("/tmp/hybrid-dam-runtime-target"))
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    dam = root / "elasticy/sim/dam"
    out = args.build_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    paths = {str(p.parent) for tree in (root / "elasticy/src", args.bsc_contrib)
             for p in tree.rglob("*.bsv")}
    paths.update((str(dam / "node"), str(dam / "tests/node")))
    bsc = shutil.which("bsc") or "bsc"
    common = ["+RTS", "-K256M", "-RTS", "-sim", "-cpp", "-aggressive-conditions",
              "-Xcpp", "-Wno-invalid-pp-token", "-show-schedule",
              "-D", "HYBRID_VC", "-D", "SIM_SCALAR_BITS=4", "-D", "CHIPLET_SYSTEM",
              "-D", "CHIPLET_GRID_N=2", "-D", "CHIPLET_GRID_X=2", "-D", "CHIPLET_GRID_Y=1",
              "-bdir", str(out), "-simdir", str(out), "-info-dir", str(out),
              "-p", "+:" + ":".join(sorted(paths))]
    env = dict(os.environ, LC_ALL="C", CARGO_TARGET_DIR=str(args.target_dir),
               CXX=str(root / "elasticy/res/bsc_cxx_wrapper.sh"))

    def run(label, command, timeout=300):
        begin = time.monotonic()
        log_path = out / f"{label}.log"
        with log_path.open("w") as log:
            result = subprocess.run(command, cwd=out, env=env, stdout=log,
                                    stderr=subprocess.STDOUT, timeout=timeout)
        text = log_path.read_text()
        print(f"{label}: {time.monotonic() - begin:.1f}s", flush=True)
        if result.returncode or FAILURE.search(text):
            raise SystemExit(text[-12000:])

    harness = dam / "tests/node/DamLifecycleHarness.bsv"
    run("compile", [bsc, *common, "-u", "-g", "mkDamLifecycleHarness", str(harness)])
    run("native", ["c++", "-std=c++17", "-O2", "-fPIC", "-c",
                   str(dam / "node/native/node_bridge.cpp"), "-o", str(out / "bridge.o")])
    run("link", [bsc, *common, "-e", "mkDamLifecycleHarness", "-o", str(out / "node"),
                 "-parallel-sim-link", "4", "-Xc++", "-O0", str(out / "bridge.o")])
    run("runtime-build", ["cargo", "build", "--offline", "--locked", "--manifest-path",
                          str(dam / "runtime/Cargo.toml")])

    model = dict(grid_n=2, width=5, height=6, lanes=110, data_words=43,
                 config_words=256, protocol_version=4, transport_mode=1,
                 data_bits=1364, control_bits=472, data_vcs=4, data_depth=2,
                 control_depth=2, skid_slots=4, grid_x=2, grid_y=1)
    (out / "model.json").write_text(json.dumps(model))
    (out / "instructions.hex").write_text("00000000\n")
    config = dict(grid_n=2, grid_x=2, grid_y=1, model=str(out / "node"),
                  instructions=str(out / "instructions.hex"), data_dir=str(out),
                  run_dir=str(out / "run"), max_cycles=4000, epoch_cycles=32,
                  quiet_cycles=8, credits=1, period=1)
    (out / "config.json").write_text(json.dumps(config))
    run("simulate", [str(args.target_dir / "debug/elasticy-dam"), "fabric",
                     str(out / "config.json")], timeout=300)

    worker_paths = [out / f"run/chip_{index}.log" for index in range(2)]
    assert all(path.is_file() for path in worker_paths), "missing worker log"
    worker_logs = [path.read_text() for path in worker_paths]
    report_path = out / "run/report.json"
    completion_path = out / "run/completion.log"
    assert report_path.is_file() and completion_path.is_file(), "missing drained-completion marker"
    report = json.loads(report_path.read_text())
    assert "CHIPLET_GLOBAL_DONE" in completion_path.read_text()

    expected = FOURTH_TOKENS
    evidence(worker_logs, report, expected)
    expected += 1  # Temporary test-only expectation mutation: the checker must reject real logs.
    try:
        evidence(worker_logs, report, expected)
    except AssertionError as error:
        print(f"checker-mutation: rejected expected_fourth_tokens={expected}: {error}", flush=True)
    else:
        raise AssertionError("checker accepted mutated fourth-stream token expectation")
    expected -= 1  # Restore the literal and prove the unmutated checker still accepts the evidence.
    evidence(worker_logs, report, expected)

    fourth = re.search(r"LIFECYCLE_STREAM stream=3 e2e=(\d+) private=(\d+)", worker_logs[1])
    print("PASS two real DAM workers: adjacent routers 4->5, three private reservations, "
          f"fourth E2E={fourth.group(1)} then private={fourth.group(2)}, "
          "tail32/span31, one request/end per stream, endpoint-idle and globally drained")


if __name__ == "__main__":
    main()
