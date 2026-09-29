#!/usr/bin/env python3
"""Replay the exact PMU-failing control stream; no model weights required."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]

def sha(data):
    return hashlib.sha256(data).hexdigest()

def prepare(output):
    manifest = json.loads((HERE / "manifest.json").read_text())
    archive = HERE / "inputs.tar.gz"
    if sha(archive.read_bytes()) != manifest["archive_sha256"]:
        raise ValueError("Reproduction archive checksum mismatch")
    output.mkdir(parents=True, exist_ok=False)
    data = output / "data"
    data.mkdir()
    with tarfile.open(archive, "r:gz") as bundle:
        members = bundle.getmembers()
        if len(members) != len(manifest["input_sha256"]):
            raise ValueError("Unexpected fixture member count")
        for member in members:
            if not member.isfile() or member.name not in manifest["input_sha256"]:
                raise ValueError("Unexpected fixture member")
            content = bundle.extractfile(member).read()
            if sha(content) != manifest["input_sha256"][member.name]:
                raise ValueError("Fixture checksum mismatch: " + member.name)
            (data / member.name).write_bytes(content)
    config = dict(grid_x=4, grid_y=4, grid_n=1, chiplet=False,
                  design="monolithic-n4-4x4", transport_mode="hybrid",
                  scalar_bits=1, opt_level=1, link_mode="ordinary",
                  credits=1, period=1, bypass=True,
                  offchip_read_refill=2, offchip_write_refill=1,
                  offchip_refill_period=1, epoch_cycles=256, quiet_cycles=20,
                  max_cycles=20000000, instructions=str(data / "instructions.hex"),
                  data_dir=str(data), run_dir=str(output / "run"))
    path = output / "config.json"
    path.write_text(json.dumps(config, indent=2) + "\n")
    return path

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True,
                        help="Fresh output directory; existing paths are rejected")
    parser.add_argument("--prepare-only", action="store_true")
    parser.add_argument("--timeout-secs", type=float, default=86400)
    args = parser.parse_args()
    config = prepare(args.output.resolve())
    print("Prepared verified inputs: " + str(config), flush=True)
    if args.prepare_only:
        return 0
    env = os.environ.copy()
    env.update(DAM_MOCK_TENSOR_READS="1", DAM_MOCK_TENSOR_WRITES="1",
               DAM_OFFCHIP_READ_REFILL="2", DAM_OFFCHIP_WRITE_REFILL="1",
               DAM_OFFCHIP_REFILL_PERIOD="1")
    result = subprocess.run([sys.executable, str(ROOT / "elasticy/sim/dam/cli.py"),
                             "run", str(config), "--timeout-secs", str(args.timeout_secs)],
                            cwd=ROOT / "elasticy", env=env)
    print("Inspect per-node logs in " + str(args.output.resolve() / "run"), flush=True)
    return result.returncode

if __name__ == "__main__":
    raise SystemExit(main())
