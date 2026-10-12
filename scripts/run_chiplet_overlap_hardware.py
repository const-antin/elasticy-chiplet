#!/usr/bin/env python3
"""Build and validate the ten-kernel elasticy RTL overlap experiment (BSC + Icarus)."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

from run_chiplet_overlap import plot

ROOT = Path(__file__).resolve().parents[1]
TOP = "mkChipletOverlapTest"


def checked(command, log, cwd, env):
    with log.open("w") as stream:
        result = subprocess.run(list(map(str, command)), cwd=cwd, env=env,
                                stdout=stream, stderr=subprocess.STDOUT, timeout=1800)
    if result.returncode:
        raise RuntimeError(f"Command failed; see {log}\n{log.read_text()[-5000:]}")


def parse(log):
    text = log.read_text()
    if re.search(r"(?:FATAL|FAIL|timeout|bad weight|bad DMA|count/capacity mismatch)", text):
        raise AssertionError(f"Hardware failure in {log}")
    matches = re.findall(r"OVERLAP_PASS cycles=(\d+) kernels=(\d+) overlap_cycles=(\d+) max_slots=(\d+)", text)
    assert len(matches) == 1, f"Missing/duplicate hardware completion in {log}"
    cycles, kernels, overlap_cycles, slots = map(int, matches[0])
    assert kernels == 10
    events = [dict(lane=lane.replace("_", " "), job=int(k), start=int(a), end=int(b))
              for lane, k, a, b in re.findall(
                  r"OVERLAP_EVENT lane=(\w+) kernel=(\d+) start=(\d+) end=(\d+)", text)]
    results = [(int(k), int(v)) for k, v in re.findall(r"OVERLAP_RESULT kernel=(\d+) value=(\d+)", text)]
    assert [k for k, _ in results] == list(range(10)), "Missing or reordered kernel results"
    previous = 0
    for k, value in results:
        expected = sum((k*64+i+1)*(previous % 7+1+i) for i in range(64))
        assert value == expected, f"Kernel {k}: {value} != {expected}"
        previous = expected
    ready = {int(k): int(c) for k, c in re.findall(r"OVERLAP_READY kernel=(\d+) cycle=(\d+)", text)}
    assert len(ready) == 10 and len(events) == 40
    def event(k, lane):
        found = [e for e in events if e["job"] == k and e["lane"] == lane]
        assert len(found) == 1
        return found[0]
    for k in range(10):
        a, w, c, t = [event(k, lane) for lane in ("activation RX", "weight DMA", "compute", "result TX")]
        assert all(e["start"] < e["end"] for e in (a, w, c, t))
        assert c["start"] >= max(a["end"], w["end"], ready[k])
        # Last MAC emits the result into TX on the same boundary cycle.
        assert t["start"] >= c["end"]-1
        if k:
            assert a["start"] >= event(k-1, "result TX")["end"], "Violated kernel dependency"
    return dict(cycles=cycles, outputs=[v for _, v in results], events=events,
                max_weight_slots=slots, weight_compute_overlap_cycles=overlap_cycles)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bsc", default=shutil.which("bsc"), help="Path to Bluespec compiler")
    parser.add_argument("--output-dir", type=Path, default=ROOT / "examples/chiplet_overlap/out/hardware_regular")
    parser.add_argument("--build-dir", type=Path, help="Reuse a build directory only with matching build defines")
    parser.add_argument("--skip-build", action="store_true", help="Use executable already in output-dir/build")
    parser.add_argument("--no-plots", action="store_true")
    parser.add_argument("--report-only", action="store_true", help="Recheck existing run logs and regenerate the report")
    args = parser.parse_args()
    if not args.report_only and not args.skip_build and not args.bsc:
        parser.error("put bsc on PATH or pass --bsc /path/to/bsc")
    if not args.report_only and not args.skip_build and not shutil.which("iverilog"):
        parser.error("iverilog is required to run the generated RTL")
    out = args.output_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    build = (args.build_dir or out / "build").resolve()
    build.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, LC_ALL="C")
    binary = build / "chiplet-overlap"
    if not args.skip_build and not args.report_only:
        dirs = []
        for name in ["src", "test", "bsc-contrib/Libraries", "res"]:
            base = ROOT / "elasticy" / name
            dirs += [base, *sorted(p for p in base.rglob("*") if p.is_dir())]
        common = [args.bsc, "-verilog", "-bdir", build, "-vdir", build, "-info-dir", build]
        source = ROOT / "elasticy/test/SCU/Groups/ChipletOverlapTest.bsv"
        checked(common + ["-u", "-cpp", "-aggressive-conditions", "+RTS", "-K256M", "-RTS", "-steps-max-intervals", "100",
                "-p", "+:" + ":".join(map(str, dirs)),
                "-D", "CHIPLET_SYSTEM", "-D", "CHIPLET_GRID_N=1",
                "-D", "CACHE_CHIP_NUM_PMU=9", "-D", "CACHE_CHIP_ENDPOINTS=9",
                "-D", "ADDRESS_STREAM_EXTERNAL_MEMORY", "-g", TOP, source], out/"build.log", build, env)
        compile_text = (out/"build.log").read_text()
        assert "(G0021)" not in compile_text, "A hardware rule can never fire; inspect build.log"
        checked(common + ["-e", TOP, "-vsim", "iverilog", "-o", binary], out/"link.log", build, env)
    reports = {}
    for name, flags in [("serialized", ["+serial"]), ("overlapped", []), ("one_slot", ["+one-slot"])]:
        log = out / f"{name}.log"
        if not args.report_only:
            checked([binary, *flags], log, build, env)
        reports[name] = parse(log)
        print(f'{name}: {reports[name]["cycles"]:,} cycles; {reports[name]["weight_compute_overlap_cycles"]:,} weight/compute overlap cycles', flush=True)
    a, b, control = (reports[k] for k in ("serialized", "overlapped", "one_slot"))
    assert a["outputs"] == b["outputs"] == control["outputs"]
    assert a["weight_compute_overlap_cycles"] == control["weight_compute_overlap_cycles"] == 0
    assert b["weight_compute_overlap_cycles"] > 0
    assert b["cycles"] < a["cycles"] and b["cycles"] < control["cycles"]
    assert b["max_weight_slots"] == 2 and control["max_weight_slots"] == 1
    assert 45000 <= b["cycles"] <= 60000, "Default overlap workload should take roughly 50k cycles"
    report = dict(model="elasticy RTL (Icarus), actual IO+3Meta+regular linked-storage PMU group; paced testbench memory/link and integer MAC",
                  params=dict(jobs=10, words=64, slots=2, dependent=True),
                  serialized=a, overlapped=b, one_slot=control, speedup=a["cycles"]/b["cycles"])
    (out/"report.json").write_text(json.dumps(report, indent=2)+"\n")
    if not args.no_plots:
        plot(report, out/"timeline.png", "Elasticy / RTL · 10 dependent kernels",
             subtitle="Actual IO → Meta → Meta → Meta → regular PMU • paced external memory/link • BSV integer MAC")
    (out/"index.html").write_text(f'''<!doctype html><html lang="en"><meta charset="utf-8">
<title>Elasticy: ten-kernel overlap</title><style>body{{font:18px/1.5 system-ui;margin:40px;max-width:1500px;color:#24354b}}img{{width:100%}}td,th{{padding:10px;text-align:left}}a{{color:#125cbb}}</style>
<h1>10 dependent kernels in elasticy / RTL</h1>
<p>The compiled BSV IO group issues 640 checked memory reads through IO → Meta → Meta → Meta → PMU. The regular linked-storage PMU stores and replays weights through its actual handshakes. Two bounded slots permit next-kernel prefetch while a BSV integer MAC consumes current weights.</p>
<table><tr><th>Mode</th><th>Cycles</th><th>Weight/compute overlap</th></tr>
<tr><td>Serialized</td><td>{a['cycles']:,}</td><td>0</td></tr>
<tr><td>Two slots</td><td>{b['cycles']:,}</td><td>{b['weight_compute_overlap_cycles']:,}</td></tr>
<tr><td>One slot</td><td>{control['cycles']:,}</td><td>0</td></tr></table>
<p><strong>{report['speedup']:.2f}× speedup.</strong> All 10 kernel results agree with an independent reference. Each successor waits for the preceding result to be transmitted. The run waits for both End streams and hardware group completion.</p>
<p>This is an elasticy BSV hardware fixture, not dfsim or the native Rust model. External memory and chiplet-link latency are paced by the fixture; it is not a full multi-chip mesh or mapped matmul benchmark. The fixture's MAC performs actual integer arithmetic with a configured issue interval. This run uses the regular BSV_PMU backend.</p>
<a href="report.json">Execution trace and results</a> · <a href="overlapped.log">RTL log</a>
''' + ('' if args.no_plots else '<p><img src="timeline.png" alt="Ten-kernel Bluesim timeline"></p>') + '</html>')
    print(f"PASS: ten kernels, correctness, dependencies, capacity, overlap controls and hardware completion.\nReport: {out/'index.html'}")


if __name__ == "__main__":
    main()
