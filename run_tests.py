#!/usr/bin/env python3
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable


@dataclass(frozen=True)
class DiscoveredTest:
    rel_file: str
    module: str
    line: int
    expect_failure: bool

    @property
    def stable_id(self) -> str:
        # Avoid collisions if multiple files define same module name.
        safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", self.rel_file)
        return f"{self.module}__{safe}"


MODULE_RE = re.compile(r"\bmodule\s+(mk[^\s(]+)\s*\(\s*Test\s*\)\s*;", re.MULTILINE)
EXPECT_FAILURE_RE = re.compile(r"\[\s*expect_failure\s*\]", re.IGNORECASE)


def iter_bsv_files(root: Path) -> Iterable[Path]:
    # "all files ending in .bsv", but avoid scanning generated/build outputs.
    skip_dir_prefixes = (
        ".git",
        "build_b_sim",
        "build_v",
        "verilog_RTL",
        "test_results",
        "bin",
    )
    for dirpath, dirnames, filenames in os.walk(root):
        rel_dir = os.path.relpath(dirpath, root)
        rel_first = rel_dir.split(os.sep, 1)[0] if rel_dir != "." else ""
        if rel_first and any(rel_first.startswith(p) for p in skip_dir_prefixes):
            dirnames[:] = []
            continue

        # Prune subdirectories in-place
        pruned = []
        for d in dirnames:
            if any(d.startswith(p) for p in skip_dir_prefixes):
                continue
            pruned.append(d)
        dirnames[:] = pruned

        for fn in filenames:
            if fn.endswith(".bsv"):
                yield Path(dirpath) / fn


def discover_tests(root: Path) -> list[DiscoveredTest]:
    tests: list[DiscoveredTest] = []
    for path in iter_bsv_files(root):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue

        lines = text.splitlines()
        for m in MODULE_RE.finditer(text):
            module = m.group(1)
            # Determine line number of the `module ...;` declaration.
            decl_pos = m.start()
            decl_line = text.count("\n", 0, decl_pos) + 1

            # Heuristic: [expect_failure] is placed on same line or a nearby comment line above.
            start_line_idx = max(0, decl_line - 1 - 5)
            end_line_idx = min(len(lines), decl_line - 1 + 1)
            neighborhood = "\n".join(lines[start_line_idx:end_line_idx])
            expect_failure = EXPECT_FAILURE_RE.search(neighborhood) is not None

            rel = os.path.relpath(path, root)
            tests.append(
                DiscoveredTest(
                    rel_file=rel,
                    module=module,
                    line=decl_line,
                    expect_failure=expect_failure,
                )
            )

    # Stable ordering for reproducible runs.
    tests.sort(key=lambda t: (t.rel_file, t.line, t.module))
    return tests


def run_one_test(
    root: Path,
    t: DiscoveredTest,
    out_dir: Path,
    timeout_s: float | None,
) -> tuple[bool, int]:
    stdout_path = out_dir / f"{t.stable_id}.out"
    stderr_path = out_dir / f"{t.stable_id}.err"

    cmd = [
        "make",
        "lightning",
        f"TOPFILE={t.rel_file}",
        f"TOPMODULE={t.module}",
    ]

    env = os.environ.copy()
    env["LC_ALL"] = "C"
    env["LANG"] = "C"

    start = time.time()
    rc: int
    timed_out = False

    with stdout_path.open("wb") as out_f, stderr_path.open("wb") as err_f:
        try:
            p = subprocess.run(
                cmd,
                cwd=str(root),
                env=env,
                stdout=out_f,
                stderr=err_f,
                timeout=timeout_s,
            )
            rc = int(p.returncode)
        except subprocess.TimeoutExpired:
            timed_out = True
            rc = 124
            err_f.write(
                f"TIMEOUT after {timeout_s}s running: {' '.join(cmd)}\n".encode("utf-8")
            )

        duration_s = time.time() - start
        out_f.write(f"\n[run_tests.py] duration_s={duration_s:.3f}\n".encode("utf-8"))
        err_f.write(
            f"\n[run_tests.py] exit_code={rc} timed_out={timed_out}\n".encode("utf-8")
        )

    # Determine expected outcome based on exit code.
    if t.expect_failure:
        passed = rc != 0 and not timed_out
    else:
        passed = rc == 0 and not timed_out

    return passed, rc


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(
        description="Discover and run Bluespec tests (module mk*(Test);)."
    )
    ap.add_argument(
        "file_substring",
        nargs="?",
        default="",
        help="Only run tests whose source filename contains this substring.",
    )
    ap.add_argument(
        "module_substring",
        nargs="?",
        default="",
        help="Only run tests whose module name contains this substring.",
    )
    ap.add_argument(
        "--list",
        action="store_true",
        help="List discovered tests and exit without running.",
    )
    ap.add_argument(
        "--out-dir",
        default="test_results",
        help="Directory to write per-test .out/.err logs (default: test_results).",
    )
    ap.add_argument(
        "--timeout",
        type=float,
        default=240.0,
        help="Per-test timeout seconds (default: 240). Use 0 to disable.",
    )
    args = ap.parse_args(argv)

    root = Path(__file__).resolve().parent
    out_dir = root / args.out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    tests = discover_tests(root)
    if args.file_substring:
        tests = [t for t in tests if args.file_substring in t.rel_file]
    if args.module_substring:
        tests = [t for t in tests if args.module_substring in t.module]

    if args.list:
        for t in tests:
            ef = " [expect_failure]" if t.expect_failure else ""
            print(f"{t.rel_file}:{t.line} {t.module}{ef}")
        return 0

    if not tests:
        print("No tests found (module mk*(Test);).", file=sys.stderr)
        return 2

    timeout_s = None if args.timeout == 0 else float(args.timeout)
    fail_count = 0

    for t in tests:
        print(f"==== Running {t.module} from {t.rel_file} ====")
        passed, rc = run_one_test(root, t, out_dir, timeout_s)

        if passed:
            if t.expect_failure:
                print(f"✅ PASS (expected failure): {t.module} (exit={rc})")
            else:
                print(f"✅ PASS: {t.module}")
        else:
            fail_count += 1
            out_p = out_dir / f"{t.stable_id}.out"
            err_p = out_dir / f"{t.stable_id}.err"
            if t.expect_failure:
                print(
                    f"❌ FAIL (expected non-zero exit): {t.module} (exit={rc}). Logs: {out_p} {err_p}"
                )
            else:
                print(
                    f"❌ FAIL: {t.module} (exit={rc}). Logs: {out_p} {err_p}"
                )
        print("")

    if fail_count:
        print(f"{fail_count} test(s) failed.")
        return 1
    print("All tests passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

