#!/usr/bin/env python3
"""Reproduce the PMUMaxPerformance sweep; see membench.md for usage."""

import argparse
import csv
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import shutil
import subprocess
import sys
import time
from threading import Event

ROOT = Path(__file__).resolve().parent
PROGRAM = Path("test/Programs/Compiled/PMUMaxPerformance.bsv")
SYSTEM = "src/System/ModernHeteroSystem.bsv"
SIZES = [2**i for i in range(11)]
END = "Printer received end token"
CYCLE = re.compile(r"\[CC:\s*(\d+)\]")
SAVE = re.compile(r"VC Interconnect -> CU \[Port\s+0\]\s+\([^)]*\) to \(4,\s*9\):")
DATA = re.compile(r"\bTag_Data\s*(?:<|\{\s*tpl_1:)\s*(?:tagged\s+)?Tag_(?:Tile|Scalar)\b")
PARAMETER = re.compile(r"\btypedef\s+\d+\s+NUM_TILES_PER_GROUP\s*;")
STORAGE = re.compile(r"\bstorage_limit:\s*\d+")
BUFFER_RANK = re.compile(r"Tag_Bufferize\s+BufferizeConfig\s*\{\s*rank:\s*(\d+)")


def parameterize(source, tiles, storage_limit):
    if len(PARAMETER.findall(source)) != 1 or len(STORAGE.findall(source)) != 1:
        raise ValueError("Expected exactly one NUM_TILES_PER_GROUP typedef and storage_limit field")
    return STORAGE.sub(f"storage_limit: {storage_limit}",
                       PARAMETER.sub(f"typedef {tiles} NUM_TILES_PER_GROUP;", source))


def point_color(throughput):
    return "green" if throughput >= 0.99 else "yellow" if throughput >= 0.9 else "red"


def measure(lines):
    """Count payload transfers up to the end marker, with gaps in the span."""
    ports = {name: {"count": 0, "first_cycle": None, "last_cycle": None}
             for name in ("save", "read")}
    ended = False
    for line in lines:
        if END in line:
            ended = True
            break
        if not DATA.search(line):
            continue
        name = "save" if SAVE.search(line) else "read" if "Printer received message:" in line else None
        if name is None:
            continue
        match = CYCLE.search(line)
        if match is None:
            raise ValueError(f"Missing cycle in {name} data event")
        cycle = int(match[1])
        port = ports[name]
        if port["last_cycle"] is not None and cycle < port["last_cycle"]:
            raise ValueError(f"Nonmonotonic {name} cycles")
        if port["first_cycle"] is None:
            port["first_cycle"] = cycle
        port["last_cycle"] = cycle
        port["count"] += 1
    if not ended:
        raise ValueError("Incomplete simulation: no Printer end token")
    for name, port in ports.items():
        if port["count"] < 2 or port["last_cycle"] <= port["first_cycle"]:
            raise ValueError(f"Undefined {name} throughput: fewer than two data cycles")
        port["throughput"] = port["count"] / (port["last_cycle"] - port["first_cycle"])
    if ports["save"]["count"] != ports["read"]["count"]:
        raise ValueError(f"Save/read data counts differ: {ports}")
    return ports


def run_logged(command, cwd, log, timeout, stop_at_end=False, cancel=None):
    """Watch a disk log without retaining huge traces; reap the whole process group."""
    env = {**os.environ, "LC_ALL": "C", "LANG": "C"}
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open("wb") as output, log.open("rb") as reader:
        process = subprocess.Popen(command, cwd=cwd, env=env, stdout=output,
                                   stderr=subprocess.STDOUT, start_new_session=True)
        deadline = time.monotonic() + timeout
        tail = b""
        found = False
        try:
            while True:
                if cancel is not None and cancel.is_set():
                    raise RuntimeError(f"Cancelled; see {log}")
                chunk = reader.read(1024 * 1024)
                tail = tail + chunk
                if stop_at_end and END.encode() in tail:
                    found = True
                    break
                tail = tail[-len(END):]
                status = process.poll()
                if status is not None:
                    # Drain bytes written just before exit before checking the marker.
                    rest = reader.read()
                    found = stop_at_end and END.encode() in tail + rest
                    if found:
                        break
                    if status != 0 or stop_at_end:
                        raise RuntimeError(f"Command exited {status} without successful completion; see {log}")
                    break
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"Timed out after {timeout:g}s; see {log}")
                if not chunk:
                    time.sleep(0.05)
        finally:
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
            # Also terminate descendants if the make parent already exited.
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()


def prepare_runtime(root, point_dir):
    """Give each simulation private input files while sharing read-only build assets."""
    runtime = point_dir / "runtime"
    runtime.mkdir(exist_ok=True)
    for name in ("Makefile", "res", "dpi", "build", "src", "test", "bsc-contrib"):
        link = runtime / name
        if link.is_symlink():
            link.unlink()
        link.symlink_to(root / name, target_is_directory=name != "Makefile")
    for path in root.glob("*.hex"):
        shutil.copy2(path, runtime / path.name)
    shutil.copy2(point_dir / "instructions.hex", runtime / "instructions.hex")
    return runtime


def simulate_point(point_dir, size, timeout, cancel):
    run_logged(["make", "b_sim", f"TOPFILE={SYSTEM}", "TOPMODULE=mkModernHeteroSystemTest"],
               point_dir / "runtime", point_dir / "simulation.log", timeout,
               stop_at_end=True, cancel=cancel)
    with (point_dir / "simulation.log").open() as log:
        point = {"tiles": size, **measure(log)}
    # The fixture emits 32 groups of N tiles. Catch stale/wrong instructions,
    # including accidental cross-talk between concurrent runs.
    if point["save"]["count"] != 32 * size:
        raise ValueError(f"Expected {32 * size} data flits for {size} tiles; "
                         f"observed {point['save']['count']}; see {point_dir / 'simulation.log'}")
    return point


def write_results(out, results):
    results["points"].sort(key=lambda p: p["tiles"])
    temporary = out / "results.json.tmp"
    temporary.write_text(json.dumps(results, indent=2) + "\n")
    temporary.replace(out / "results.json")
    with (out / "results.csv").open("w", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(["tiles", "port", "data_flits", "first_cycle", "last_cycle", "flits_per_cycle"])
        for point in results["points"]:
            for name in ("save", "read"):
                p = point[name]
                writer.writerow([point["tiles"], name, p["count"], p["first_cycle"],
                                 p["last_cycle"], p["throughput"]])


def plot_results(out, results):
    os.environ.setdefault("MPLCONFIGDIR", str(out / ".matplotlib"))
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.lines import Line2D

    points = sorted(results["points"], key=lambda p: p["tiles"])
    if not points:
        raise ValueError("No completed points to plot")
    upper = max(1.06, max(p[port]["throughput"] for p in points for port in ("save", "read")) * 1.09)
    legend = [Line2D([], [], marker="o", linestyle="", color=color,
                     markeredgecolor="#333333", label=label)
              for color, label in [("green", "≥ 0.99"), ("yellow", "0.90–<0.99"), ("red", "< 0.90")]]
    for port, title in (("save", "Write port · PMU data input"), ("read", "Read port · Printer output")):
        fig, ax = plt.subplots(figsize=(10, 5.5), layout="constrained")
        xs = [p["tiles"] for p in points]
        ys = [p[port]["throughput"] for p in points]
        ax.plot(xs, ys, color="#94a3b8", linewidth=1.3, zorder=2)
        ax.scatter(xs, ys, c=[point_color(y) for y in ys], edgecolors="#333333", s=65, zorder=3)
        for x, y in zip(xs, ys):
            ax.annotate(f"{y:.3f}", (x, y), xytext=(0, 10), textcoords="offset points", ha="center", fontsize=9)
        ax.set_xscale("log", base=2)
        ax.set_xticks(SIZES, labels=[str(n) for n in SIZES])
        ax.set_xlim(0.8, 1280)
        ax.set_ylim(0, upper)
        ax.set_xlabel("Chunk size · NUM_TILES_PER_GROUP (tiles)")
        ax.set_ylabel("Throughput (data flits / cycle)")
        ax.set_title(title + f" · rank: {results['buffer_rank']} · storage_limit: {results['storage_limit']}"
                     + f"\n{len(points)} / 11 sweep points · first-to-last data flit window", loc="left", pad=14)
        ax.grid(True, alpha=0.2)
        ax.axhline(0.99, color="green", linewidth=0.6, alpha=0.35, linestyle="--")
        ax.axhline(0.90, color="#b59a00", linewidth=0.6, alpha=0.35, linestyle="--")
        ax.legend(handles=legend, loc="lower right", title="Data flits / cycle")
        fig.text(0.5, -0.025, "data_flits / (last_data_cycle − first_data_cycle) · control-only flits excluded",
                 ha="center", fontsize=9)
        for extension in ("png", "svg"):
            fig.savefig(out / f"{port}.{extension}", dpi=180, bbox_inches="tight")
        plt.close(fig)


def fingerprint():
    digest = hashlib.sha256()
    paths = [ROOT / PROGRAM, ROOT / "Makefile", ROOT / "res/Include_Makefile.mk"]
    paths += sorted((ROOT / "src").rglob("*.bsv"))
    for path in paths:
        digest.update(str(path.relative_to(ROOT)).encode())
        digest.update(path.read_bytes())
    return digest.hexdigest()


def sweep(args, out):
    source = (ROOT / PROGRAM).read_text()
    parameterize(source, 1, args.storage_limit)
    rank_match = BUFFER_RANK.search(source)
    if rank_match is None:
        raise ValueError("Cannot identify Bufferize rank in the benchmark program")
    flags = (ROOT / "src/DebugFlags.bsv").read_text()
    if not re.search(r"`define\s+DEBUG_INTERCONNECT\s+1\b", flags):
        raise ValueError("Enable DEBUG_INTERCONNECT=1 in src/DebugFlags.bsv for save measurements")
    signature = fingerprint()
    simulator = ROOT / "build/bin/mkModernHeteroSystemTest_b_sim.so"
    binary_signature = hashlib.sha256(simulator.read_bytes()).hexdigest()
    results = {"metric": "data_flits / (last_data_cycle - first_data_cycle)",
               "save_destination": {"x": 4, "y": 9, "port": 0},
               "source_sha256": signature, "simulator_sha256": binary_signature,
               "storage_limit": args.storage_limit, "buffer_rank": int(rank_match[1]), "points": []}
    if (args.point or args.resume) and (out / "results.json").exists():
        results = json.loads((out / "results.json").read_text())
        if (results["source_sha256"] != signature or results["simulator_sha256"] != binary_signature
                or results["storage_limit"] != args.storage_limit):
            raise ValueError("Sources, simulator, or storage limit differ from saved sweep; use a fresh --output directory")
        if args.point:
            results["points"] = [p for p in results["points"] if p["tiles"] != args.point]
    write_results(out, results)
    # A failed rerun must not leave old plots looking like the new measurements.
    for port in ("save", "read"):
        for extension in ("png", "svg"):
            (out / f"{port}.{extension}").unlink(missing_ok=True)
    if not (ROOT / "build/bin/mkModernHeteroSystemTest_b_sim").exists():
        raise ValueError("No system simulator found at build/bin/mkModernHeteroSystemTest_b_sim; build it first")
    generated = ROOT / "build/membench/PMUMaxPerformance.bsv"
    generated.parent.mkdir(parents=True, exist_ok=True)
    instructions = ROOT / "instructions.hex"
    original = instructions.read_bytes() if instructions.exists() else None
    cancel = Event()
    pool = ThreadPoolExecutor(max_workers=args.jobs)
    futures = []
    try:
        completed = {p["tiles"] for p in results["points"]}
        for size in [args.point] if args.point else SIZES:
            if args.resume and size in completed:
                continue
            print(f"[storage_limit={args.storage_limit}, {size:4} tiles] encoding and simulating…", flush=True)
            point_dir = out / f"tiles_{size:04}"
            point_dir.mkdir(parents=True, exist_ok=True)
            variant = parameterize(source, size, args.storage_limit)
            generated.write_text(variant)
            (point_dir / "PMUMaxPerformance.bsv").write_text(variant)
            run_logged(["make", "lightning", f"TOPFILE={generated.relative_to(ROOT)}",
                        "TOPMODULE=mkPackedConfigsSmoke"], ROOT,
                       point_dir / "encode.log", args.build_timeout)
            (point_dir / "instructions.hex").write_bytes(instructions.read_bytes())
            prepare_runtime(ROOT, point_dir)
            futures.append(pool.submit(simulate_point, point_dir, size, args.timeout, cancel))
        for future in as_completed(futures):
            point = future.result()
            results["points"].append(point)
            write_results(out, results)
            print(f"[storage_limit={args.storage_limit}, {point['tiles']:4} tiles] save={point['save']['throughput']:.6f}, "
                  f"read={point['read']['throughput']:.6f}, "
                  f"data flits={point['save']['count']}", flush=True)
    finally:
        cancel.set()
        pool.shutdown(wait=True, cancel_futures=True)
        if original is None:
            instructions.unlink(missing_ok=True)
        else:
            instructions.write_bytes(original)
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--point", type=int, choices=SIZES, help="Run only this chunk size; merge into matching saved sweep")
    modes.add_argument("--plot-only", action="store_true", help="Recreate plots from results.json without building or simulating")
    parser.add_argument("--output", type=Path, default=ROOT / "membench_results")
    parser.add_argument("--storage-limit", type=int, choices=(2, 20), help="Run only this storage limit (default: both, 2 then 20)")
    parser.add_argument("--resume", action="store_true", help="Keep matching completed points and run only missing points")
    parser.add_argument("--jobs", type=int, default=4, help="Concurrent simulations, each with private inputs (default: 4)")
    parser.add_argument("--timeout", type=float, default=10800, help="Simulation timeout per point, seconds (default: 10800)")
    parser.add_argument("--build-timeout", type=float, default=1800, help="Timeout per build/encoding command, seconds")
    args = parser.parse_args()
    if args.timeout <= 0 or args.build_timeout <= 0 or args.jobs < 1:
        parser.error("Timeouts and jobs must be positive")
    base = args.output.resolve()
    try:
        limits = [args.storage_limit] if args.storage_limit is not None else [2, 20]
        for limit in limits:
            args.storage_limit = limit
            out = base / f"storage_limit_{limit}"
            out.mkdir(parents=True, exist_ok=True)
            results = json.loads((out / "results.json").read_text()) if args.plot_only else sweep(args, out)
            plot_results(out, results)
    except (OSError, ValueError, RuntimeError, ImportError) as error:
        print(f"membench: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("membench: interrupted; stopped child processes and restored instructions.hex", file=sys.stderr)
        return 130
    print(f"Saved measurements and plots to {base}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
