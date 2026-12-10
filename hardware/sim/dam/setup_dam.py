#!/usr/bin/env python3
"""Reproduce the local DAM fork without modifying hwsim's dependency."""
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parent
PIN = "73e2b10793e45921829f959a700e73cc8118b03e"
REMOTE = "https://github.com/const-antin/DAM-RS.git"


def git(*args, **kwargs):
    return subprocess.run(["git", *map(str, args)], **kwargs)


def main():
    dest = ROOT / "deps/dam"
    dest.parent.mkdir(parents=True, exist_ok=True)
    if not dest.exists():
        git("clone", REMOTE, dest, check=True)
        git("-C", dest, "checkout", "--detach", PIN, check=True)
    head = git("-C", dest, "rev-parse", "HEAD", check=True,
               capture_output=True, text=True).stdout.strip()
    if head != PIN:
        raise SystemExit(f"Existing dam/ is at {head}, expected {PIN}; refusing to reset it")
    print(f"DAM pinned to {PIN} from {REMOTE}.")


if __name__ == "__main__":
    main()
