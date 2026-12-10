#!/usr/bin/env python3
"""Compile and simulate the bounded hybrid router with three legal partitions."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from run_vc_transport_probe import _build_and_run


def run(out, contrib):
    root = Path(__file__).resolve().parents[1]
    hardware = root / "hardware"
    bsc = os.environ.get("BSC") or shutil.which("bsc")
    if not bsc:
        raise SystemExit("bsc is required")
    paths = {str(p.parent) for tree in ("src", "res", "bsc-contrib/Libraries")
             for p in (hardware / tree).rglob("*.bsv")}
    if contrib:
        paths.add(str(contrib.resolve()))
    for vcs, slots in ((4, 8), (2, 8), (3, 6)):
        def common(build):
            return [bsc, "-sim", "-aggressive-conditions", "-cpp", "-Xcpp",
                    "-Wno-invalid-pp-token", "-D", "CHIPLET_SYSTEM", "-D",
                    "CHIPLET_GRID_N=2", "-D", "SIM_SCALAR_BITS=4", "-D",
                    f"HYBRID_DATA_VCS={vcs}", "-D", f"HYBRID_DIRECTION_SLOTS={slots}",
                    "-bdir", str(build), "-simdir",
                    str(build), "-info-dir", str(build), "-p",
                    ":".join(["+", *sorted(paths)])]
        _build_and_run(common=common,
                       source=root / "tests/fixtures/vc_transport/HybridVCRouterProbe.bsv",
                       top="mkHybridVCRouterProbe", name=f"router-{vcs}vc", out=out,
                       env=dict(os.environ, LC_ALL="C"),
                       verdicts=("PASS hybrid mixed executable", "PASS hybrid injection continuous",
                                 "PASS hybrid ejection continuous", "PASS hybrid bounded capacity",
                                 "PASS hybrid full start continuous",
                                 "PASS hybrid router transport"))
        for case in ("invalid-owner", "invalid-epoch", "invalid-class", "protected-binding", "live-release", "live-rebind", "invalid-vc"):
            build = out / f"router-{vcs}vc"
            result = subprocess.run([str(build / "probe"), "+" + case], cwd=build,
                                    env=dict(os.environ, LC_ALL="C"), text=True,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30)
            (build / f"{case}.log").write_text(result.stdout)
            marker = "HYBRID_ROUTER_INVALID binding_not_empty" if case.startswith("live-") else "HYBRID_ROUTER_INVALID"
            if marker not in result.stdout or "PASS hybrid router transport" in result.stdout:
                raise SystemExit(f"{case}: missing diagnostic {marker}\n{result.stdout[-2000:]}")
            print(f"PASS hybrid rejects {case} vcs={vcs}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path)
    parser.add_argument("--bsc-contrib", type=Path)
    args = parser.parse_args()
    if args.build_dir:
        run(args.build_dir.resolve(), args.bsc_contrib)
    else:
        with tempfile.TemporaryDirectory(prefix="hybrid-router-") as directory:
            run(Path(directory), args.bsc_contrib)
