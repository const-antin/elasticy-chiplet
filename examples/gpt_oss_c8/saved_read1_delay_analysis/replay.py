"""Verify and replay the frozen analysis. Requires Python 3.11, numpy, matplotlib."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("destination", type=Path, help="New directory for extracted inputs and replay")
a = p.parse_args()
a.destination.mkdir(parents=True, exist_ok=False)
archive = Path(__file__).with_name("delay-analysis.tar.gz")
with tarfile.open(archive) as t:
    manifest = json.load(t.extractfile("manifest.json"))
    for member in t.getmembers():
        path = Path(member.name)
        if path.is_absolute() or ".." in path.parts or not (member.isfile() or member.isdir()):
            raise ValueError(f"Unsafe archive member: {member.name}")
    for name, expected in manifest["files"].items():
        h = hashlib.sha256()
        size = 0
        with t.extractfile(name) as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
                size += len(chunk)
        if h.hexdigest() != expected["sha256"] or size != expected["bytes"]:
            raise ValueError(f"Checksum mismatch: {name}")
    t.extractall(a.destination)
commands = [
    ["analyze_gpt_oss_delays.py", "--out", "out", "--run", "run", "--output-dir", "replay-analysis"],
    ["analyze_end_token_gaps.py", "--out", "out", "--run", "run", "--output", "replay-analysis/end-token-gaps.json"],
    ["analyze_flashdecode_tail.py", "--out", "out", "--run", "run", "--output-dir", "replay-analysis"],
    ["plot_gpt_oss_delays.py", "--output-dir", "replay-analysis"],
]
for script, *args in commands:
    subprocess.run([sys.executable, "scripts/" + script, *args], cwd=a.destination, check=True)
print("Verified", len(manifest["files"]), "inputs; replay saved in", a.destination / "replay-analysis")
