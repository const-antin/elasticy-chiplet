#!/usr/bin/env python3
"""Check accumulating-PMU stop tokens under independent timing/backpressure.

Requires bsc and a C++ compiler. The fixture contains the first 64 reduction
groups' stop tokens from dynamic_combined_elasticy's successful 3x3 run.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def run(out):
    root = Path(__file__).resolve().parents[1]
    hardware = root / "elasticy"
    fixture = root / "tests/fixtures/pmu_accum_timing"
    out.mkdir(parents=True, exist_ok=True)
    for path in fixture.glob("*.hex"):
        shutil.copyfile(path, out / path.name)
    paths = sorted({str(p.parent) for tree in ("src", "res", "bsc-contrib/Libraries")
                    for p in (hardware / tree).rglob("*.bsv")})
    bsc = os.environ.get("BSC") or shutil.which("bsc")
    if not bsc:
        raise SystemExit("bsc is required")
    env = dict(os.environ, LC_ALL="C")
    common = [bsc, "+RTS", "-K3G", "-RTS", "-sim", "-aggressive-conditions", "-cpp",
              "-Xcpp", "-Wno-invalid-pp-token", "-D", "CHIPLET_SYSTEM",
              "-D", "CHIPLET_GRID_N=2", "-D", "SIM_SCALAR_BITS=4",
              "-bdir", str(out), "-simdir", str(out), "-info-dir", str(out),
              "-p", ":".join(["+", *paths])]
    for args in (["-u", "-g", "mkPMUAccumTimingProbe", str(fixture / "PMUAccumTimingProbe.bsv")],
                 ["-e", "mkPMUAccumTimingProbe", "-o", str(out / "probe"),
                  "-parallel-sim-link", "8", "-Xc++", "-O0"]):
        subprocess.run(common + args, cwd=out, env=env, check=True)
    result = subprocess.run([str(out / "probe")], cwd=out, env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (out / "run.log").write_text(result.stdout)
    if result.returncode or "FAIL" in result.stdout or "PASS accumulating" not in result.stdout:
        raise SystemExit(result.stdout[-4000:])
    print(result.stdout.splitlines()[-1])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path, help="retain build artifacts and run.log")
    args = parser.parse_args()
    if args.build_dir:
        run(args.build_dir.resolve())
    else:
        with tempfile.TemporaryDirectory(prefix="pmu-accum-timing-") as directory:
            run(Path(directory))
