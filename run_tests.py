#!/usr/bin/env python3
from __future__ import annotations

import argparse
import concurrent.futures
import json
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
    timeout_s: float | None

    @property
    def stable_id(self) -> str:
        # Avoid collisions if multiple files define same module name.
        safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", self.rel_file)
        return f"{self.module}__{safe}"


MODULE_RE = re.compile(r"\bmodule\s+(mk[^\s(]+)\s*\(\s*Test\s*\)\s*;", re.MULTILINE)
EXPECT_FAILURE_RE = re.compile(r"\[\s*expect_failure\s*\]", re.IGNORECASE)
TIMEOUT_MINUTES_RE = re.compile(
    r"\[\s*timeout(?:_minutes)?\s*=\s*([0-9]+(?:\.[0-9]+)?)\s*\]",
    re.IGNORECASE,
)


def iter_bsv_files(root: Path) -> Iterable[Path]:
    # "all files ending in .bsv", but avoid scanning generated/build outputs.
    skip_dir_prefixes = (
        ".git",
        # New unified build output directory (preferred).
        "build",
        # Legacy build outputs (kept for backwards compatibility / old checkouts).
        "build_b_sim",
        "build_v",
        "verilog_RTL",
        # Test output directories.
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


def discover_tests(repo_root: Path, scan_root: Path | None = None) -> list[DiscoveredTest]:
    # By convention, auto-discovered tests live under `test/`.
    # (This avoids accidentally treating modules under `src/` as runnable tests.)
    if scan_root is None:
        scan_root = repo_root / "test"

    tests: list[DiscoveredTest] = []
    for path in iter_bsv_files(scan_root):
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
            timeout_s: float | None = None
            tm = TIMEOUT_MINUTES_RE.search(neighborhood)
            if tm:
                timeout_s = float(tm.group(1)) * 60.0

            rel = os.path.relpath(path, repo_root)
            tests.append(
                DiscoveredTest(
                    rel_file=rel,
                    module=module,
                    line=decl_line,
                    expect_failure=expect_failure,
                    timeout_s=timeout_s,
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
    make_vars: dict[str, str] | None = None,
) -> tuple[bool, int]:
    stdout_path = out_dir / f"{t.stable_id}.out"
    stderr_path = out_dir / f"{t.stable_id}.err"

    cmd = [
        "make",
        "lightning",
        f"TOPFILE={t.rel_file}",
        f"TOPMODULE={t.module}",
    ]
    if make_vars:
        for k, v in make_vars.items():
            cmd.append(f"{k}={v}")

    env = os.environ.copy()
    env["LC_ALL"] = "C"
    env["LANG"] = "C"

    start = time.time()
    rc: int
    timed_out = False

    effective_timeout_s = t.timeout_s if t.timeout_s is not None else timeout_s

    with stdout_path.open("wb") as out_f, stderr_path.open("wb") as err_f:
        try:
            p = subprocess.run(
                cmd,
                cwd=str(root),
                env=env,
                stdout=out_f,
                stderr=err_f,
                timeout=effective_timeout_s,
            )
            rc = int(p.returncode)
        except subprocess.TimeoutExpired:
            timed_out = True
            rc = 124
            err_f.write(
                f"TIMEOUT after {effective_timeout_s}s running: {' '.join(cmd)}\n".encode(
                    "utf-8"
                )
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
        default="build/test_results",
        help=(
            "Directory to write per-test .out/.err logs (default: build/test_results)."
        ),
    )
    ap.add_argument(
        "--timeout",
        type=float,
        default=600.0,
        help=(
            "Default per-test timeout seconds (default: 600). "
            "Can be overridden per-test in BSV via e.g. `// [timeout_minutes=6]`. "
            "Use 0 to disable timeouts."
        ),
    )
    ap.add_argument(
        "--write-json",
        action="store_true",
        help="Write a machine-readable results.json into --out-dir.",
    )
    ap.add_argument(
        "--jobs",
        type=int,
        default=1,
        help="Number of tests to run in parallel (default: 1).",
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
            to = (
                f" [timeout_minutes={t.timeout_s/60.0:g}]"
                if t.timeout_s is not None
                else ""
            )
            print(f"{t.rel_file}:{t.line} {t.module}{ef}{to}")
        return 0

    if not tests:
        print("No tests found (module mk*(Test);).", file=sys.stderr)
        return 2

    timeout_s = None if args.timeout == 0 else float(args.timeout)
    fail_count = 0
    results: list[dict[str, object]] = []
    failed: list[dict[str, object]] = []

    if args.jobs < 1:
        print("--jobs must be >= 1", file=sys.stderr)
        return 2

    def _timeout_desc(t: DiscoveredTest) -> str:
        effective_timeout_s = t.timeout_s if t.timeout_s is not None else timeout_s
        if effective_timeout_s is None:
            return "timeout=disabled"
        return f"timeout={effective_timeout_s:.0f}s"

    def _make_vars_for(t: DiscoveredTest) -> dict[str, str] | None:
        # In parallel mode, isolate per-test build outputs to avoid any collisions
        # (e.g. same TOPMODULE name in multiple files).
        if args.jobs <= 1:
            return None
        build_root = f"build/test_builds/{t.stable_id}"
        return {"BUILD_ROOT": build_root}

    def _record_result(t: DiscoveredTest, passed: bool, rc: int) -> dict[str, object]:
        out_p = out_dir / f"{t.stable_id}.out"
        err_p = out_dir / f"{t.stable_id}.err"
        return {
            "file": t.rel_file,
            "line": t.line,
            "module": t.module,
            "expect_failure": t.expect_failure,
            "timeout_s": t.timeout_s,
            "passed": passed,
            "exit_code": rc,
            "stdout": str(out_p),
            "stderr": str(err_p),
        }

    if args.jobs == 1:
        for t in tests:
            print(f"==== Running {t.module} from {t.rel_file} ({_timeout_desc(t)}) ====")
            passed, rc = run_one_test(root, t, out_dir, timeout_s, _make_vars_for(t))
            rec = _record_result(t, passed, rc)
            results.append(rec)

            if passed:
                if t.expect_failure:
                    print(f"✅ PASS (expected failure): {t.module} (exit={rc})")
                else:
                    print(f"✅ PASS: {t.module}")
            else:
                fail_count += 1
                failed.append(rec)
                out_p = out_dir / f"{t.stable_id}.out"
                err_p = out_dir / f"{t.stable_id}.err"
                if t.expect_failure:
                    print(
                        f"❌ FAIL (expected non-zero exit): {t.module} (exit={rc}). Logs: {out_p} {err_p}"
                    )
                else:
                    print(f"❌ FAIL: {t.module} (exit={rc}). Logs: {out_p} {err_p}")
            print("")
    else:
        print(f"Running {len(tests)} tests with --jobs={args.jobs} ...\n")

        def _worker(t: DiscoveredTest) -> tuple[DiscoveredTest, bool, int]:
            passed, rc = run_one_test(root, t, out_dir, timeout_s, _make_vars_for(t))
            return (t, passed, rc)

        # `run_one_test` is subprocess-heavy; threads are sufficient and avoid pickling.
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as ex:
            futs = [ex.submit(_worker, t) for t in tests]
            for fut in concurrent.futures.as_completed(futs):
                t, passed, rc = fut.result()
                rec = _record_result(t, passed, rc)
                results.append(rec)

                if passed:
                    if t.expect_failure:
                        print(f"✅ PASS (expected failure): {t.module} (exit={rc})")
                    else:
                        print(f"✅ PASS: {t.module}")
                else:
                    fail_count += 1
                    failed.append(rec)
                    out_p = out_dir / f"{t.stable_id}.out"
                    err_p = out_dir / f"{t.stable_id}.err"
                    if t.expect_failure:
                        print(
                            f"❌ FAIL (expected non-zero exit): {t.module} (exit={rc}). Logs: {out_p} {err_p}"
                        )
                    else:
                        print(f"❌ FAIL: {t.module} (exit={rc}). Logs: {out_p} {err_p}")

        # Keep JSON output stable and human-friendly.
        results.sort(key=lambda r: (str(r["file"]), int(r["line"]), str(r["module"])))

    if args.write_json:
        (out_dir / "results.json").write_text(
            json.dumps(
                {
                    "total": len(results),
                    "failed": fail_count,
                    "results": results,
                },
                indent=2,
                sort_keys=True,
            )
            + "\n",
            encoding="utf-8",
        )

    # If running in GitHub Actions, write a nice summary panel.
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        lines: list[str] = []
        lines.append("## Bluespec tests\n")
        lines.append(f"- Total: **{len(results)}**\n")
        lines.append(f"- Jobs: **{args.jobs}**\n")
        lines.append(
            f"- Default timeout: **{('disabled' if timeout_s is None else str(timeout_s)+'s')}**\n"
        )
        if fail_count:
            lines.append(f"- Failed: **{fail_count}**\n\n")
            lines.append("### Failed tests\n")
            for r in failed:
                tmo = (
                    f", timeout={int(r['timeout_s'])}s"
                    if r.get("timeout_s") is not None
                    else ""
                )
                lines.append(
                    f"- `{r['module']}` from `{r['file']}` (exit={r['exit_code']}{tmo})  \n"
                    f"  logs: `{r['stdout']}`, `{r['stderr']}`\n"
                )
        else:
            lines.append("- Failed: **0**\n")
        Path(summary_path).write_text("".join(lines), encoding="utf-8")

    if fail_count:
        print("Failed tests:")
        for r in failed:
            tmo = (
                f" timeout={int(r['timeout_s'])}s"
                if r.get("timeout_s") is not None
                else (
                    f" timeout={int(timeout_s)}s"
                    if timeout_s is not None
                    else " timeout=disabled"
                )
            )
            print(
                f"- {r['module']} ({r['file']}:{r['line']}) exit={r['exit_code']}{tmo}"
            )
        print(f"\n{fail_count} test(s) failed.")
        return 1
    print("All tests passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

