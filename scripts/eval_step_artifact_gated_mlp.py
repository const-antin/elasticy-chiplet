#!/usr/bin/env python3
"""Sweep runner for STeP artifact Gated MLP (Slide 62 & 64) on Elasticy grid_n=4 DAM.

Sweeps M in [64, 128, 256, 512, 1024] on `monolithic-n4-2x2` (1 chiplet,
2 read credits, 1 write credit) and writes `results/step_artifact_grid4/gated_mlp.csv`.

Supports:
  - Local execution (default)
  - Hybrid EDO execution (`--edo`): runs `-c`/`-p` locally (under Symbolica lock),
    rsyncs `step/` + `compiler/` to EDO, runs `-e` on EDO with `DAM_MIN_START_CYCLE=1200`,
    and copies `hwsim/dam/run-*/report.json` back locally.
  - `--reuse-pnr`: skip `-c`/`-p` when `PackedConfigs.bsv` already exists.
  - `--pnr-only`: run local `-c`/`-p` only (no `-e`, preserves existing CSV).
"""

from __future__ import annotations

import argparse
import csv
import fcntl
import json
import os
import re
import shlex
import subprocess
import sys
import time
from contextlib import contextmanager
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
PROGRAM = "step_artifact_gated_mlp"
DESIGN = "monolithic-n4-2x2"
LOCK_PATH = Path("/tmp/elasticy_symbolica.lock")
CSV_PATH = REPO_ROOT / "results" / "step_artifact_grid4" / "gated_mlp.csv"
RUNS_DIR = REPO_ROOT / "results" / "step_artifact_grid4" / "runs"

SWEEP_M = [64, 128, 256, 512, 1024]
READ_CREDITS = 2
WRITE_CREDITS = 1
DAM_MAX_CYCLES = 50_000_000
SUBPROCESS_GRACE_SECS = 90

DEFAULT_EDO_SOCK = "/tmp/codex-edo-isca-padded.sock"
DEFAULT_EDO_HOST = "hossfeld@edo-rhel8.stanford.edu"
DEFAULT_EDO_REPO = "/tmp/hossfeld-step-artifact-grid4"
DEFAULT_EDO_PYTHON = "/usr/bin/python3.12"
DEFAULT_EDO_BSC_BIN = "/home/hossfeld/gptoss4-prefetch-ab-20261119/tools/bsc/bin"

CSV_FIELDS = [
    "workload",
    "sweep_param",
    "sweep_value",
    "shapes",
    "tile_config",
    "design",
    "read_credits",
    "write_credits",
    "status",
    "cycles",
    "pnr_wirelength",
    "pnr_secs",
    "sim_wall_secs",
    "offchip_read_grants",
    "offchip_write_grants",
    "notes",
]


@contextmanager
def symbolica_lock():
    """Serialize pnr invocations across parallel workers via fcntl.flock."""
    LOCK_PATH.parent.mkdir(parents=True, exist_ok=True)
    with open(LOCK_PATH, "w") as fh:
        print(f"[gated_mlp] waiting for Symbolica lock: {LOCK_PATH}", flush=True)
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        print(f"[gated_mlp] acquired Symbolica lock: {LOCK_PATH}", flush=True)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
            print(f"[gated_mlp] released Symbolica lock: {LOCK_PATH}", flush=True)


def wait_for_worktree_bsc(poll_secs: float = 10.0) -> None:
    """Wait if any local bsc node-cache build for this worktree is still running."""
    pattern = f"{REPO_ROOT}.*bsc"
    while True:
        res = subprocess.run(
            ["pgrep", "-f", pattern],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        pids = [line.strip() for line in res.stdout.splitlines() if line.strip()]
        if not pids:
            return
        print(f"[gated_mlp] waiting for worktree bsc build (pids={pids})...", flush=True)
        time.sleep(poll_secs)


def run_cmd(cmd: list[str], env: dict[str, str], timeout: int) -> tuple[int, str, float]:
    """Run command, capture combined stdout/stderr, return (rc, output, wall_secs)."""
    print(f"+ {' '.join(cmd)}", flush=True)
    t0 = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            cwd=REPO_ROOT,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
        )
        return proc.returncode, proc.stdout, time.monotonic() - t0
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        return -9, out + f"\n[eval] subprocess timed out after {timeout}s\n", time.monotonic() - t0


def find_packed_configs(out_dir: Path) -> Path | None:
    for rel in ("compiler/graph/PackedConfigs.bsv", "compiler/PackedConfigs.bsv"):
        p = out_dir / rel
        if p.exists():
            return p
    return None


def parse_pnr_wirelength(output: str) -> int | None:
    m = re.search(r"Wirelength:\s*(\d+)", output)
    return int(m.group(1)) if m else None


def load_existing_csv_meta(csv_path: Path) -> dict[int, dict[str, str]]:
    meta: dict[int, dict[str, str]] = {}
    if not csv_path.exists():
        return meta
    try:
        with open(csv_path, newline="") as f:
            for r in csv.DictReader(f):
                try:
                    m_val = int(r["sweep_value"])
                except Exception:
                    continue
                meta[m_val] = r
    except Exception:
        pass
    return meta


def parse_dam_report(out_dir: Path, output: str) -> dict:
    """Extract cycles, offchip grants, and timing info from DAM report.json."""
    reports = sorted(
        out_dir.rglob("dam/run-*/report.json"),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    if reports:
        data = json.loads(reports[0].read_text())
        return {
            "cycles": data.get("execution_cycles"),
            "global_done_cycle": data.get("global_done_cycle"),
            "start_cycle": data.get("start_cycle"),
            "offchip_read_grants": data.get("offchip_read_grants"),
            "offchip_write_grants": data.get("offchip_write_grants"),
            "offchip_read_refill": data.get("offchip_read_refill"),
            "offchip_write_refill": data.get("offchip_write_refill"),
            "dam_wall_secs": data.get("wall_seconds"),
            "report_path": str(reports[0]),
        }
    m = re.search(r"CHIPLET_EXECUTION_CYCLES=(\d+)", output)
    return {"cycles": int(m.group(1)) if m else None}


def write_csv(csv_path: Path, rows: list[dict]) -> None:
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    with open(csv_path, "w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=CSV_FIELDS)
        writer.writeheader()
        writer.writerows(rows)


def run_edo_sim(
    *,
    out_dir: Path,
    m_val: int,
    edo_sock: str,
    edo_host: str,
    edo_repo: str,
    edo_python: str,
    edo_bsc_bin: str,
    min_start_cycle: int,
    dam_timeout_secs: int,
    env: dict[str, str],
) -> tuple[int, str, float]:
    """Rsync step/ + compiler/ to EDO, run -e remotely, and copy hwsim/dam/ back."""
    remote_run_dir = f"{edo_repo}/results/step_artifact_grid4/runs/gated_mlp_M{m_val}"
    ssh_cmd = ["ssh", "-S", edo_sock, edo_host]
    rsync_ssh = f"ssh -S {edo_sock}"

    # Ensure remote run dir exists and clean stale remote hwsim/dam/ so we fetch the fresh report.
    rc, out_mk, _ = run_cmd(
        ssh_cmd + [f"mkdir -p {shlex.quote(remote_run_dir)} && rm -rf {shlex.quote(remote_run_dir + '/hwsim/dam')}"],
        env=env,
        timeout=60,
    )
    if rc != 0:
        return rc, f"[edo mkdir failed]\n{out_mk}", 0.0

    # Rsync step/ and compiler/ to EDO
    for sub in ("step", "compiler"):
        src = out_dir / sub
        if not src.exists():
            return 1, f"[edo rsync] missing local dir: {src}", 0.0
        rc, out_rs, _ = run_cmd(
            ["rsync", "-az", "--delete", "-e", rsync_ssh, f"{src}/", f"{edo_host}:{remote_run_dir}/{sub}/"],
            env=env,
            timeout=120,
        )
        if rc != 0:
            return rc, f"[edo rsync {sub} failed]\n{out_rs}", 0.0

    # Run ONLY -e on EDO (unset broken Debian BLUESPECDIR from ~/.bashrc, use Rocky bsc + clang++)
    remote_cmd = (
        f"unset BLUESPECDIR && "
        f"export PATH={shlex.quote(edo_bsc_bin + ':/home/hossfeld/.cargo/bin:/usr/bin:/bin')} && "
        f"export CXX=/usr/bin/clang++ && "
        f"cd {shlex.quote(edo_repo)} && "
        f"DAM_BUILD_JOBS=16 "
        f"DAM_MIN_START_CYCLE={min_start_cycle} "
        f"DAM_MOCK_TENSOR_READS=1 "
        f"DAM_MOCK_TENSOR_WRITES=1 "
        f"DAM_OFFCHIP_READ_REFILL={READ_CREDITS} "
        f"DAM_OFFCHIP_WRITE_REFILL={WRITE_CREDITS} "
        f"DAM_OFFCHIP_REFILL_PERIOD=1 "
        f"STEP_ARTIFACT_M={m_val} "
        f"{shlex.quote(edo_python)} scripts/run_flow.py {PROGRAM} -e "
        f"--design {DESIGN} "
        f"--elasticy-backend dam "
        f"--dam-scalar-bits 1 "
        f"--dam-max-cycles {DAM_MAX_CYCLES} "
        f"--dam-timeout-secs {dam_timeout_secs} "
        f"--out-dir {shlex.quote(remote_run_dir)}"
    )
    rc, out_e, sim_wall_secs = run_cmd(
        ssh_cmd + [remote_cmd],
        env=env,
        timeout=dam_timeout_secs + SUBPROCESS_GRACE_SECS,
    )

    # Copy hwsim/dam/ back locally (--delete ensures we never read stale local start_cycle=33 reports)
    local_dam_dir = out_dir / "hwsim" / "dam"
    local_dam_dir.mkdir(parents=True, exist_ok=True)
    run_cmd(
        [
            "rsync",
            "-az",
            "--delete",
            "-e",
            rsync_ssh,
            f"{edo_host}:{remote_run_dir}/hwsim/dam/",
            f"{local_dam_dir}/",
        ],
        env=env,
        timeout=120,
    )
    return rc, out_e, sim_wall_secs


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--edo", action="store_true", help="Run -e remotely on EDO via SSH ControlMaster")
    parser.add_argument("--edo-sock", default=DEFAULT_EDO_SOCK)
    parser.add_argument("--edo-host", default=DEFAULT_EDO_HOST)
    parser.add_argument("--edo-repo", default=DEFAULT_EDO_REPO)
    parser.add_argument("--edo-python", default=DEFAULT_EDO_PYTHON)
    parser.add_argument("--edo-bsc-bin", default=DEFAULT_EDO_BSC_BIN)
    parser.add_argument("--reuse-pnr", action="store_true", help="Skip local -c/-p if PackedConfigs.bsv exists")
    parser.add_argument("--resume", action="store_true", help="Preserve existing ok rows with matching min_start_cycle in CSV")
    parser.add_argument("--pnr-only", action="store_true", help="Run local -c/-p only (skip -e and CSV write)")
    parser.add_argument("--min-start-cycle", type=int, default=None, help="DAM_MIN_START_CYCLE (default: 1200 for --edo, 0 local)")
    parser.add_argument("--dam-timeout-secs", type=int, default=None, help="DAM timeout in seconds (default: 600 for --edo, 300 local)")
    parser.add_argument("--csv", type=Path, default=CSV_PATH)
    parser.add_argument("--sizes", type=int, nargs="*", default=SWEEP_M)
    args = parser.parse_args()

    min_start_cycle = args.min_start_cycle if args.min_start_cycle is not None else (1200 if args.edo else 0)
    dam_timeout_secs = args.dam_timeout_secs if args.dam_timeout_secs is not None else (600 if args.edo else 300)

    RUNS_DIR.mkdir(parents=True, exist_ok=True)
    python_bin = str(REPO_ROOT / ".venv" / "bin" / "python")
    existing_csv = load_existing_csv_meta(args.csv)

    base_env = os.environ.copy()
    base_env.update(
        {
            "PYO3_USE_ABI3_FORWARD_COMPATIBILITY": "1",
            "DAM_MOCK_TENSOR_READS": "1",
            "DAM_MOCK_TENSOR_WRITES": "1",
            "DAM_OFFCHIP_READ_REFILL": str(READ_CREDITS),
            "DAM_OFFCHIP_WRITE_REFILL": str(WRITE_CREDITS),
            "DAM_OFFCHIP_REFILL_PERIOD": "1",
        }
    )
    if min_start_cycle > 0:
        base_env["DAM_MIN_START_CYCLE"] = str(min_start_cycle)

    rows: list[dict] = []
    stop_after_failure: str | None = None

    for m_val in args.sizes:
        shapes = f"X[{m_val},256],W_gate[256,512],W_up[256,512],W_down[512,256],Y[{m_val},256]"
        tile_config = "m=16,k=256,n=32,n_down=256"
        row = {
            "workload": "gated_mlp",
            "sweep_param": "M",
            "sweep_value": m_val,
            "shapes": shapes,
            "tile_config": tile_config,
            "design": DESIGN,
            "read_credits": READ_CREDITS,
            "write_credits": WRITE_CREDITS,
            "status": "",
            "cycles": "",
            "pnr_wirelength": "",
            "pnr_secs": "",
            "sim_wall_secs": "",
            "offchip_read_grants": "",
            "offchip_write_grants": "",
            "notes": "",
        }

        if args.resume and not args.pnr_only and m_val in existing_csv:
            prev = existing_csv[m_val]
            if prev.get("status") == "ok" and f"min_start_cycle={min_start_cycle}" in prev.get("notes", ""):
                print(f"[gated_mlp] M={m_val}: resuming, keeping existing ok row (cycles={prev.get('cycles')})", flush=True)
                rows.append(prev)
                write_csv(args.csv, rows)
                continue

        if stop_after_failure is not None and not args.pnr_only:
            row["status"] = "skipped_after_timeout"
            row["notes"] = f"skipped after earlier {stop_after_failure}"
            rows.append(row)
            write_csv(args.csv, rows)
            continue

        out_dir = RUNS_DIR / f"gated_mlp_M{m_val}"
        run_env = dict(base_env, STEP_ARTIFACT_M=str(m_val))
        pnr_meta_path = out_dir / "pnr_meta.json"

        packed = find_packed_configs(out_dir)
        if args.reuse_pnr and packed is not None and (out_dir / "step").exists():
            print(f"[gated_mlp] M={m_val}: reusing existing PnR ({packed})", flush=True)
            if pnr_meta_path.exists():
                meta = json.loads(pnr_meta_path.read_text())
                if meta.get("pnr_wirelength") is not None:
                    row["pnr_wirelength"] = meta["pnr_wirelength"]
                if meta.get("pnr_secs") is not None:
                    row["pnr_secs"] = f"{float(meta['pnr_secs']):.2f}"
            elif m_val in existing_csv:
                row["pnr_wirelength"] = existing_csv[m_val].get("pnr_wirelength", "")
                row["pnr_secs"] = existing_csv[m_val].get("pnr_secs", "")
        else:
            # 1. Compile (-c) locally
            rc, out_c, _ = run_cmd(
                [
                    python_bin,
                    "scripts/run_flow.py",
                    PROGRAM,
                    "-c",
                    "--design",
                    DESIGN,
                    "--out-dir",
                    str(out_dir),
                ],
                env=run_env,
                timeout=120,
            )
            if rc != 0:
                row["status"] = "error"
                row["notes"] = f"compile failed (rc={rc}): {out_c.splitlines()[-1] if out_c.splitlines() else ''}"
                if not args.pnr_only:
                    rows.append(row)
                    write_csv(args.csv, rows)
                    stop_after_failure = f"compile error at M={m_val}"
                continue

            # 2. Place-and-route (-p) locally under Symbolica lock
            with symbolica_lock():
                rc, out_p, pnr_secs = run_cmd(
                    [
                        python_bin,
                        "scripts/run_flow.py",
                        PROGRAM,
                        "-p",
                        "--design",
                        DESIGN,
                        "--out-dir",
                        str(out_dir),
                    ],
                    env=run_env,
                    timeout=180,
                )
            row["pnr_secs"] = f"{pnr_secs:.2f}"
            wl = parse_pnr_wirelength(out_p)
            if wl is not None:
                row["pnr_wirelength"] = wl
            if rc != 0:
                row["status"] = "error"
                row["notes"] = f"pnr failed (rc={rc}): {out_p.splitlines()[-1] if out_p.splitlines() else ''}"
                if not args.pnr_only:
                    rows.append(row)
                    write_csv(args.csv, rows)
                    stop_after_failure = f"pnr error at M={m_val}"
                continue
            pnr_meta_path.write_text(json.dumps({"pnr_wirelength": wl, "pnr_secs": round(pnr_secs, 2)}, indent=2) + "\n")
            print(f"[gated_mlp] M={m_val}: PnR done (wl={wl}, pnr_secs={pnr_secs:.2f}s)", flush=True)

        if args.pnr_only:
            continue

        # 3. Elasticy DAM simulation (-e) — local or remote on EDO
        if args.edo:
            rc, out_e, sim_wall_secs = run_edo_sim(
                out_dir=out_dir,
                m_val=m_val,
                edo_sock=args.edo_sock,
                edo_host=args.edo_host,
                edo_repo=args.edo_repo,
                edo_python=args.edo_python,
                edo_bsc_bin=args.edo_bsc_bin,
                min_start_cycle=min_start_cycle,
                dam_timeout_secs=dam_timeout_secs,
                env=run_env,
            )
        else:
            wait_for_worktree_bsc()
            rc, out_e, sim_wall_secs = run_cmd(
                [
                    python_bin,
                    "scripts/run_flow.py",
                    PROGRAM,
                    "-e",
                    "--design",
                    DESIGN,
                    "--elasticy-backend",
                    "dam",
                    "--dam-scalar-bits",
                    "1",
                    "--dam-max-cycles",
                    str(DAM_MAX_CYCLES),
                    "--dam-timeout-secs",
                    str(dam_timeout_secs),
                    "--out-dir",
                    str(out_dir),
                ],
                env=run_env,
                timeout=dam_timeout_secs + SUBPROCESS_GRACE_SECS,
            )
        row["sim_wall_secs"] = f"{sim_wall_secs:.2f}"

        if rc != 0:
            lower = out_e.lower()
            if rc == -9 or "timed out" in lower or "timeout" in lower or "exceeded" in lower:
                row["status"] = "timeout"
                row["notes"] = f"DAM simulation exceeded {dam_timeout_secs}s (min_start_cycle={min_start_cycle})"
                stop_after_failure = f"timeout at M={m_val}"
            else:
                row["status"] = "error"
                tail = out_e.splitlines()[-1] if out_e.splitlines() else ""
                row["notes"] = f"DAM sim failed (rc={rc}): {tail}"
                stop_after_failure = f"error at M={m_val}"
            rows.append(row)
            write_csv(args.csv, rows)
            continue

        info = parse_dam_report(out_dir, out_e)
        if info.get("cycles") is None:
            row["status"] = "error"
            row["notes"] = "DAM sim exited 0 but execution_cycles not found"
            rows.append(row)
            write_csv(args.csv, rows)
            stop_after_failure = f"parse error at M={m_val}"
            continue

        row["status"] = "ok"
        row["cycles"] = info["cycles"]
        if info.get("offchip_read_grants") is not None:
            row["offchip_read_grants"] = info["offchip_read_grants"]
        if info.get("offchip_write_grants") is not None:
            row["offchip_write_grants"] = info["offchip_write_grants"]
        note_parts = [f"min_start_cycle={min_start_cycle}"]
        if info.get("start_cycle") is not None and info.get("global_done_cycle") is not None:
            note_parts.append(f"start={info['start_cycle']},done={info['global_done_cycle']}")
        if info.get("dam_wall_secs") is not None:
            note_parts.append(f"dam_wall={info['dam_wall_secs']:.2f}s")
        if args.edo:
            note_parts.append("host=edo")
        row["notes"] = "; ".join(note_parts)

        rows.append(row)
        write_csv(args.csv, rows)
        print(
            f"[gated_mlp] M={m_val}: status=ok cycles={row['cycles']} "
            f"wl={row['pnr_wirelength']} pnr={row['pnr_secs']}s sim={row['sim_wall_secs']}s "
            f"rd_grants={row['offchip_read_grants']} wr_grants={row['offchip_write_grants']} "
            f"start={info.get('start_cycle')}",
            flush=True,
        )

    if args.pnr_only:
        print("[gated_mlp] PnR-only prep complete.", flush=True)
    else:
        print(f"[gated_mlp] Sweep complete. CSV written to {args.csv}", flush=True)


if __name__ == "__main__":
    main()
