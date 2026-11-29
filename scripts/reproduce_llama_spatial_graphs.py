#!/usr/bin/env python3
"""Reproduce all six approved spatial graphs from their frozen input snapshots."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="Fresh output directory")
    parser.add_argument("--schema", required=True, type=Path, help="Generated protobuf src directory")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    fixture = root / "docs/reproduction/llama-spatial-2d-20261129"
    args.output.mkdir(parents=True, exist_ok=False)
    source = args.output / "inputs"
    source.mkdir()
    with tarfile.open(fixture / "input-graphs.tar.gz") as archive:
        archive.extractall(source, filter="data")
    sha = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
    for name, digest in json.loads((fixture / "input-files-sha256.json").read_text()).items():
        assert sha(source / name) == digest, name
    expected = json.loads((fixture / "six-size-graphs.json").read_text())
    env = dict(os.environ, LLAMA_SCHEMA_ROOT=str(args.schema.resolve()), PYTHONPATH=str(root / "scripts"))
    for n in (16, 32, 64, 128, 256, 512):
        destination = args.output / str(n) / "step"
        subprocess.run([sys.executable, "-m", "llama_spatial", str(source / str(n)), str(destination)], env=env, check=True)
        subprocess.run([sys.executable, "-m", "llama_spatial.regression", str(source / str(n)), str(destination)], env=env, check=True)
        assert sha(destination / "llama_parallel.pb") == expected[str(n)]["graph_sha256"], n
    print("All six graph hashes and structural regression checks match.")


if __name__ == "__main__":
    main()
