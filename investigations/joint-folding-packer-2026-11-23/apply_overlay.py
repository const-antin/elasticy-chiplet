#!/usr/bin/env python3
"""Check or apply the exact tested packer overlay to a matching source tree."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil


def prepare(root, checkpoint):
    manifest = json.loads((checkpoint / "manifest.json").read_text())
    pending = []
    for name, hashes in manifest["files"].items():
        source, target = checkpoint / "overlay" / name, root / name
        digest = lambda data: hashlib.sha256(data).hexdigest()
        if digest(source.read_bytes()) != hashes["after_sha256"]:
            raise ValueError(f"checkpoint hash mismatch: {name}")
        current = digest(target.read_bytes()) if target.exists() else None
        if current == hashes["after_sha256"]:
            continue
        if current != hashes["before_sha256"]:
            raise ValueError(f"source differs from tested baseline: {name}")
        pending.append((source, target))
    return pending


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source_tree", type=Path)
    parser.add_argument("--apply", action="store_true", help="write after all preflight checks pass")
    args = parser.parse_args()
    pending = prepare(args.source_tree.resolve(), Path(__file__).resolve().parent)
    if args.apply:
        for source, target in pending:
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
    print(f"{'Applied' if args.apply else 'Checked'} {len(pending)} files")


if __name__ == "__main__":
    main()
