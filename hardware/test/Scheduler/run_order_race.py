#!/usr/bin/env python3
"""Compile and run the production scheduler's consecutive-request regression."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--bsc", default=os.environ.get("BSC"))
parser.add_argument("--output-dir", type=Path)
args = parser.parse_args()
root = Path(__file__).resolve().parents[2]
bsc = args.bsc or str(root / "sim/dam/artifacts/toolchains/bsc-streaming/bin/bsc")
out = args.output_dir or Path(tempfile.mkdtemp(prefix="scheduler-order-race-"))
out.mkdir(parents=True, exist_ok=True)
paths = sorted({str(p.parent) for p in (root / "src").rglob("*.bsv")})
search = "+:" + str(Path(__file__).parent) + ":" + ":".join(paths)
env = dict(os.environ, LC_ALL="C", LANG="C")
common = [bsc, "-sim", "-cpp", "-p", search, "-bdir", str(out), "-simdir", str(out), "-info-dir", str(out)]
top = "mkSchedulerOrderRaceTest"
with (out / "build.log").open("w") as log:
    subprocess.run(common + ["-u", "-g", top, str(Path(__file__).with_name("SchedulerOrderRaceTest.bsv"))], env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    subprocess.run(common + ["-e", top, "-o", str(out / "run")], env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
result = subprocess.run([str(out / "run")], env=env, capture_output=True, text=True)
text = result.stdout + result.stderr
(out / "run.log").write_text(text)
print(text)
if result.returncode or "FAIL" in text or "PASS all four dispatched" not in text:
    raise SystemExit(1)
print("Artifacts:", out)
