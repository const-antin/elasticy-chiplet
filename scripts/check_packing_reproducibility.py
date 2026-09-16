#!/usr/bin/env python3
"""Run PnR twice in separate processes and compare executable artifacts.

Uses existing HWSIM fabric/search configuration. Outputs stay in the supplied
directory; the second run must reproduce both the files and their contents.
Elapsed-time diagnostics and visualization files are intentionally excluded.
"""
import argparse
import hashlib
from pathlib import Path
import subprocess


def main():
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pb", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--pnr", type=Path, default=root / "hwsim/target/release/pnr")
    args = parser.parse_args()
    output = args.out_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)
    snapshots = []
    for run in range(2):
        # Remove only artifacts from the previous iteration of this check.
        if snapshots:
            for name in snapshots[0]:
                (output / name).unlink()
        with (output / f"repro-{run}.log").open("w") as log:
            subprocess.run([str(args.pnr.resolve()), "--pb", str(args.pb.resolve()),
                            "--out-dir", str(output)], cwd=root / "hwsim",
                           stdout=log, stderr=subprocess.STDOUT, check=True)
        files = sorted(output.rglob("PackedConfigs.bsv")) + sorted(output.rglob("bluesim_channel_map.json"))
        if not any(p.name == "PackedConfigs.bsv" for p in files):
            raise RuntimeError("PnR did not emit PackedConfigs.bsv")
        snapshots.append({str(p.relative_to(output)): hashlib.sha256(p.read_bytes()).hexdigest()
                          for p in files})
    if snapshots[0] != snapshots[1]:
        different = sorted(name for name in snapshots[0].keys() | snapshots[1].keys()
                           if snapshots[0].get(name) != snapshots[1].get(name))
        raise RuntimeError(f"Non-reproducible artifacts: {different}")
    print(f"PASS: {len(snapshots[0])} executable/configuration artifacts identical across two processes")


if __name__ == "__main__":
    main()
