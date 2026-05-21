#!/usr/bin/env python3
"""
Run `run_flow.py` for every example program and write an HTML pass/fail report.

Default command per program:
  python3.11 scripts/run_flow.py -acds <program>

Pass = run_flow exits 0 (all requested stages succeeded).
Cross-simulator performance drift is ignored (does not fail the run).

Usage:
  python3 scripts/run_flow_all_programs.py
  python3 scripts/run_flow_all_programs.py --flags acds --python python3.11
  python3 scripts/run_flow_all_programs.py --only op_accum tiny_linear
  python3 scripts/run_flow_all_programs.py --dry-run
  python3 scripts/run_flow_all_programs.py --timeout-secs 30   # default
  python3 scripts/run_flow_all_programs.py --timeout-secs 0    # no wall-clock cap
"""

from __future__ import annotations

import argparse
import html
import os
import signal
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
PROGRAMS_DIR = REPO_ROOT / "example" / "programs"
DEFAULT_REPORT = REPO_ROOT / "example" / "out" / "run_flow_all_programs_report.html"
RUN_FLOW = REPO_ROOT / "scripts" / "run_flow.py"

# Not standalone STeP programs (helpers / package init).
SKIP_MODULES = frozenset({"__init__", "_op_test_common"})


@dataclass
class RunResult:
    program: str
    ok: bool
    exit_code: int
    duration_secs: float
    command: list[str]
    log_path: Path | None
    tail: str
    timed_out: bool = False


def discover_programs(only: list[str] | None) -> list[str]:
    if only:
        missing = [p for p in only if not (PROGRAMS_DIR / f"{p}.py").exists()]
        if missing:
            print(f"error: no such program(s): {', '.join(missing)}", file=sys.stderr)
            sys.exit(1)
        return sorted(only)

    names: list[str] = []
    for path in sorted(PROGRAMS_DIR.glob("*.py")):
        stem = path.stem
        if stem.startswith("_") or stem in SKIP_MODULES:
            continue
        names.append(stem)
    return names


def tail_of_file(path: Path, max_lines: int = 80) -> str:
    if not path.is_file():
        return ""
    try:
        lines = path.read_text(errors="replace").splitlines()
    except OSError as e:
        return f"(could not read log: {e})"
    if len(lines) <= max_lines:
        return "\n".join(lines)
    return "\n".join(lines[-max_lines:])


def _kill_process_tree(proc: subprocess.Popen[str]) -> None:
    """Terminate run_flow and any children (dfsim, build_and_simulate, etc.)."""
    if proc.poll() is not None:
        return
    if sys.platform == "win32":
        proc.kill()
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        proc.kill()
        return
    try:
        proc.wait(timeout=3)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait(timeout=5)


def run_one(
    python: str,
    flags: str,
    program: str,
    seed: int,
    dfsim_timeout_secs: int | None,
    capture_stdout: bool,
    timeout_secs: float | None,
) -> RunResult:
    cmd = [
        python,
        str(RUN_FLOW),
        f"-{flags}",
        program,
        "--seed",
        str(seed),
        "--ignore-performance",
    ]
    if dfsim_timeout_secs is not None:
        cmd.extend(["--dfsim-timeout-secs", str(dfsim_timeout_secs)])

    out_dir = REPO_ROOT / "example" / "out" / program
    log_path = out_dir / "run_flow.log"

    popen_kw: dict = {"cwd": REPO_ROOT, "text": True}
    if sys.platform != "win32":
        popen_kw["start_new_session"] = True

    proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE if capture_stdout else None,
        stderr=subprocess.STDOUT if capture_stdout else None,
        **popen_kw,
    )

    t0 = time.monotonic()
    timed_out = False
    stdout_text = ""
    try:
        stdout_text, _ = proc.communicate(timeout=timeout_secs)
    except subprocess.TimeoutExpired:
        timed_out = True
        _kill_process_tree(proc)
        try:
            stdout_text, _ = proc.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            stdout_text, _ = proc.communicate(timeout=5)
        stdout_text = stdout_text or ""
    duration = time.monotonic() - t0
    exit_code = proc.returncode if proc.returncode is not None else -1

    tail_parts: list[str] = []
    if timed_out:
        limit = f"{timeout_secs:g}s" if timeout_secs is not None else "?"
        tail_parts.append(f"*** Killed: exceeded per-program timeout ({limit}) ***")
    if capture_stdout and stdout_text:
        tail_parts.append(stdout_text)
    log_tail = tail_of_file(log_path)
    if log_tail:
        if tail_parts:
            tail_parts.append("--- run_flow.log (tail) ---")
        tail_parts.append(log_tail)
    tail = "\n".join(tail_parts).strip()

    return RunResult(
        program=program,
        ok=not timed_out and exit_code == 0,
        exit_code=exit_code,
        duration_secs=duration,
        command=cmd,
        log_path=log_path if log_path.is_file() else None,
        tail=tail,
        timed_out=timed_out,
    )


def write_html_report(
    results: list[RunResult],
    report_path: Path,
    flags: str,
    python: str,
    started_at: datetime,
) -> None:
    passed = [r for r in results if r.ok]
    failed = [r for r in results if not r.ok]
    total_secs = sum(r.duration_secs for r in results)

    def esc(s: str) -> str:
        return html.escape(s, quote=True)

    rows: list[str] = []
    for r in results:
        if r.timed_out:
            status, row_class = "timeout", "err"
        elif r.ok:
            status, row_class = "pass", "ok"
        else:
            status, row_class = "fail", "err"
        cmd_s = esc(" ".join(r.command))
        log_link = ""
        if r.log_path:
            rel = r.log_path.relative_to(REPO_ROOT)
            log_link = f'<a href="file://{esc(str(r.log_path))}">{esc(str(rel))}</a>'
        else:
            log_link = "<span class=muted>—</span>"

        detail = ""
        if not r.ok and r.tail:
            detail = (
                f'<details class="fail-log"><summary>Output / log tail</summary>'
                f'<pre>{esc(r.tail)}</pre></details>'
            )

        rows.append(
            f"""<tr class="{row_class}">
  <td><code>{esc(r.program)}</code></td>
  <td class="status {status}">{status.upper()}</td>
  <td>{r.duration_secs:.1f}s</td>
  <td>{r.exit_code}</td>
  <td><code class="cmd">{cmd_s}</code></td>
  <td>{log_link}</td>
</tr>
{detail and f'<tr class="detail {row_class}"><td colspan="6">{detail}</td></tr>' or ''}"""
        )

    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(
        f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>run_flow batch report (-{esc(flags)})</title>
  <style>
    :root {{
      --ok: #0d7a3e;
      --err: #b42318;
      --muted: #6b7280;
      --bg: #f8fafc;
      --card: #fff;
      --border: #e2e8f0;
    }}
    body {{
      font-family: system-ui, -apple-system, sans-serif;
      margin: 2rem auto;
      max-width: 1200px;
      background: var(--bg);
      color: #111;
      line-height: 1.5;
    }}
    h1 {{ margin-bottom: 0.25rem; }}
    .meta {{ color: var(--muted); font-size: 0.95rem; margin-bottom: 1.5rem; }}
    .summary {{
      display: flex;
      gap: 1rem;
      flex-wrap: wrap;
      margin-bottom: 1.5rem;
    }}
    .card {{
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 1rem 1.25rem;
      min-width: 140px;
    }}
    .card strong {{ font-size: 1.75rem; display: block; }}
    .card.pass strong {{ color: var(--ok); }}
    .card.fail strong {{ color: var(--err); }}
    table {{
      width: 100%;
      border-collapse: collapse;
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 8px;
      overflow: hidden;
    }}
    th, td {{
      padding: 0.6rem 0.75rem;
      text-align: left;
      border-bottom: 1px solid var(--border);
      vertical-align: top;
    }}
    th {{ background: #f1f5f9; font-size: 0.85rem; text-transform: uppercase; letter-spacing: 0.03em; }}
    tr.ok td.status {{ color: var(--ok); font-weight: 600; }}
    tr.err td.status {{ color: var(--err); font-weight: 600; }}
    tr.err td.status.timeout {{ color: #b45309; }}
    tr.detail td {{ background: #fffbeb; border-bottom: 1px solid var(--border); }}
    tr.err.detail td {{ background: #fef2f2; }}
    code {{ font-size: 0.88em; }}
    code.cmd {{ word-break: break-all; white-space: pre-wrap; }}
    .muted {{ color: var(--muted); }}
    details.fail-log summary {{ cursor: pointer; font-weight: 500; }}
    pre {{
      margin: 0.5rem 0 0;
      padding: 0.75rem;
      background: #1e293b;
      color: #e2e8f0;
      border-radius: 6px;
      overflow-x: auto;
      font-size: 0.8rem;
      max-height: 24rem;
      overflow-y: auto;
    }}
    ul.programs {{ columns: 2; margin: 0.5rem 0 0 1.25rem; }}
    @media (max-width: 700px) {{ ul.programs {{ columns: 1; }} }}
  </style>
</head>
<body>
  <h1>run_flow batch report</h1>
  <p class="meta">
    Started {esc(started_at.strftime("%Y-%m-%d %H:%M:%S UTC"))} ·
    Python <code>{esc(python)}</code> ·
    Flags <code>-{esc(flags)}</code> (compile, simulate, dfsim, analysis) ·
    Total wall time {total_secs:.1f}s
  </p>
  <div class="summary">
    <div class="card"><span>Programs</span><strong>{len(results)}</strong></div>
    <div class="card pass"><span>Passed</span><strong>{len(passed)}</strong></div>
    <div class="card fail"><span>Failed</span><strong>{len(failed)}</strong></div>
  </div>
  {"<section><h2>Failed</h2><ul class=programs>" + "".join(f"<li><code>{esc(r.program)}</code></li>" for r in failed) + "</ul></section>" if failed else ""}
  <table>
    <thead>
      <tr>
        <th>Program</th>
        <th>Status</th>
        <th>Duration</th>
        <th>Exit</th>
        <th>Command</th>
        <th>Log</th>
      </tr>
    </thead>
    <tbody>
{"".join(rows)}
    </tbody>
  </table>
</body>
</html>
""",
        encoding="utf-8",
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--python", default="python3.11", help="Python executable (default: python3.11)")
    parser.add_argument("--flags", default="acds", help="run_flow stage flags without dash (default: acds)")
    parser.add_argument("--seed", type=int, default=42, help="RNG seed passed to run_flow (default: 42)")
    parser.add_argument(
        "--dfsim-timeout-secs",
        type=int,
        default=None,
        metavar="N",
        help="Forwarded to run_flow --dfsim-timeout-secs",
    )
    parser.add_argument("--report", type=Path, default=DEFAULT_REPORT, help="HTML report output path")
    parser.add_argument("--only", nargs="+", metavar="PROGRAM", help="Run subset of programs (module stems)")
    parser.add_argument("--dry-run", action="store_true", help="List programs and commands, do not run")
    parser.add_argument(
        "--no-capture",
        action="store_true",
        help="Stream run_flow to terminal (no stdout in report tail)",
    )
    parser.add_argument(
        "--timeout-secs",
        type=float,
        default=30.0,
        metavar="SEC",
        help="Kill each run_flow if it exceeds this wall time (default: 30). Use 0 to disable.",
    )
    args = parser.parse_args()

    flags = "".join(c for c in args.flags if c in "cspdxeav")
    if not flags:
        print("error: --flags must include at least one of cspdxeav", file=sys.stderr)
        sys.exit(1)

    programs = discover_programs(args.only)
    if not programs:
        print("error: no programs found under example/programs/", file=sys.stderr)
        sys.exit(1)

    if args.dry_run:
        for p in programs:
            cmd = [args.python, str(RUN_FLOW), f"-{flags}", p]
            print(" ".join(cmd))
        print(f"\n{len(programs)} program(s); report would go to {args.report}")
        return

    timeout_secs: float | None = args.timeout_secs if args.timeout_secs > 0 else None

    started_at = datetime.now(timezone.utc)
    results: list[RunResult] = []
    timeout_note = f", {timeout_secs:g}s timeout per program" if timeout_secs else ""
    print(f"Running {len(programs)} program(s) with -{flags}{timeout_note} …\n")

    for i, program in enumerate(programs, 1):
        print(f"[{i}/{len(programs)}] {program}", flush=True)
        r = run_one(
            python=args.python,
            flags=flags,
            program=program,
            seed=args.seed,
            dfsim_timeout_secs=args.dfsim_timeout_secs,
            capture_stdout=not args.no_capture,
            timeout_secs=timeout_secs,
        )
        results.append(r)
        if r.timed_out:
            mark = f"TIMEOUT (>{timeout_secs:g}s)"
        elif r.ok:
            mark = "OK"
        else:
            mark = f"FAIL (exit {r.exit_code})"
        print(f"  → {mark} in {r.duration_secs:.1f}s\n", flush=True)

    write_html_report(results, args.report, flags, args.python, started_at)
    n_ok = sum(1 for r in results if r.ok)
    print(f"Report → {args.report}")
    print(f"Summary: {n_ok}/{len(results)} passed")

    if n_ok != len(results):
        sys.exit(1)


if __name__ == "__main__":
    main()
