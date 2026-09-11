#!/usr/bin/env python3
"""Run the production Bluespec reader against emitted metadata (requires bsc).

Usage: python tests/run_select_gen_probe.py
Checks values, stop tokens, End, backpressure and reconfiguration for shapes
[32], [4, 8], and [32, 1, 1]. Build products stay in a temporary directory.
"""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from test_emit_dfsim_reader_hex import emitter


def main():
    root = Path(__file__).resolve().parents[1]
    hardware = root / "elasticy"
    bsc = shutil.which("bsc")
    if bsc is None:
        raise SystemExit("bsc is required for this hardware regression")
    paths = sorted({
        str(source.parent)
        for tree in ("src", "res", "bsc-contrib/Libraries")
        for source in (hardware / tree).rglob("*.bsv")
    })
    with tempfile.TemporaryDirectory(prefix="select-gen-probe-") as directory:
        out = Path(directory)
        np.save(out / "MetadataGen_90.npy", np.arange(32, dtype=np.uint64))
        emitter._emit_spec(
            out, {"file_path_id": 90, "total_tiles": 32, "reader_kind": "metadata_gen", "metadata_bits": 128},
            random_readers=False, random_seed=42,
        )
        common = [
            bsc, "-sim", "-aggressive-conditions", "-cpp",
            "-D", "CHIPLET_SYSTEM", "-D", "CHIPLET_GRID_N=2",
            "-D", "SIM_SCALAR_BITS=4",
            "-bdir", directory, "-simdir", directory, "-info-dir", directory,
            "-p", ":".join(["+", *paths]),
        ]
        source = root / "tests/fixtures/select_gen_shape/SelectGenProbe.bsv"
        for flags in (["-u", "-g", "mkSelectGenProbe", str(source)],
                      ["-e", "mkSelectGenProbe", "-o", str(out / "probe")]):
            result = subprocess.run(common + flags, cwd=out, env=dict(os.environ, LC_ALL="C"),
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            if result.returncode:
                raise SystemExit(result.stdout)
        result = subprocess.run([str(out / "probe")], cwd=out,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        # Bluesim may exit zero even for $finish(1); check the test verdict too.
        if result.returncode or "FAIL" in result.stdout or "PASS metadata" not in result.stdout:
            raise SystemExit(result.stdout)
        print(result.stdout.splitlines()[-1])


if __name__ == "__main__":
    main()
