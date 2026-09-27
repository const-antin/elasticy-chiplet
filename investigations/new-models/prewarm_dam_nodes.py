#!/usr/bin/env python3
"""Build the monolithic 4x4 DAM node classes concurrently for model runs."""

from concurrent.futures import ThreadPoolExecutor, as_completed
import os
import argparse
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "elasticy/sim/dam"))
import backend  # noqa: E402


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--transport-mode", choices=("legacy", "hybrid"), default="legacy")
    parser.add_argument("--opt-level", type=int, choices=range(4), default=2)
    args = parser.parse_args()
    repo = ROOT / "elasticy"
    design_path = ROOT / "designs/monolithic-n4-4x4.json"
    design = backend.design_modules().Design.load(design_path)
    keys = list(design.node_classes())
    workers = int(os.environ.get("DAM_PREWARM_WORKERS", "3"))
    if workers < 1:
        raise ValueError("DAM_PREWARM_WORKERS must be positive")

    def build(key: str) -> tuple[str, Path]:
        path = backend.ensure_model(
            repo, 1, args.opt_level, 1, "ordinary", design_path=design_path,
            node_class=key, transport_mode=args.transport_mode, grid_x=4, grid_y=4,
        )
        return key, path

    with ThreadPoolExecutor(max_workers=min(workers, len(keys))) as pool:
        futures = [pool.submit(build, key) for key in keys]
        for future in as_completed(futures):
            key, path = future.result()
            print(f"[dam] ready node class {key}: {path}", flush=True)


if __name__ == "__main__":
    main()
