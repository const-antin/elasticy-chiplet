#!/usr/bin/env python3
"""Evaluate STeP Artifact Single Linear (Slide 49 & 57) on Elasticy grid_n=4 (monolithic-n4-2x2).

Supports local execution and hybrid EDO execution (--edo: local -c/-p, remote -e on EDO).
"""

from __future__ import annotations

import argparse
from contextlib import contextmanager
import csv
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import time

REPO_ROOT = Path(__file__).resolve().parents[1]
LOCK_PATH = Path("/tmp/elasticy_symbolica.lock")

WORKLOAD = "single_linear"
SWEEP_PARAM = "M"
DEFAULT_M_VALUES = [64, 128, 256, 512, 1024, 2048, 4096, 8192]
DESIGN = "monolithic-n4-2x2"
READ_CREDITS = 2
WRITE_CREDITS = 1
REFILL_PERIOD = 1
DAM_MAX_CYCLES = 50_000_000
LOCAL_DAM_TIMEOUT_SECS = 300
EDO_DAM_TIMEOUT_SECS = 600
SUBPROC_TIMEOUT_BUFFER_SECS = 120

DEFAULT_EDO_SOCKET = "/tmp/codex-edo-isca-padded.sock"
DEFAULT_EDO_HOST = "hossfeld@edo-rhel8.stanford.edu"
DEFAULT_EDO_REPO = "/tmp/hossfeld-step-artifact-grid4"
DEFAULT_EDO_BSC_BIN = "/home/hossfeld/gptoss4-prefetch-ab-20261119/tools/bsc/bin"
DEFAULT_EDO_PYTHON = "/usr/bin/python3.12"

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
    LOCK_PATH.parent.mkdir(parents=True, exist_ok=True)
    with open(LOCK_PATH, "w") as fh:
        print(f"[eval] waiting for Symbolica lock: {LOCK_PATH}", flush=True)
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        print(f"[eval] acquired Symbolica lock: {LOCK_PATH}", flush=True)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
            print(f"[eval] released Symbolica lock: {LOCK_PATH}", flush=True)


def wait_for_existing_bsc(max_wait_secs: int = 3600) -> None:
    """Wait if any local bsc/C++ node-cache build is still running."""
    cache_dir = REPO_ROOT / "hardware" / "sim" / "dam" / "artifacts" / "node-cache"
    start = time.monotonic()
    waited = False
    while True:
        busy_locks = []
        if cache_dir.is_dir():
            for lock_file in sorted(cache_dir.glob("*.lock")):
                try:
                    with open(lock_file, "r") as fh:
                        fcntl.flock(fh.fileno(), fcntl.LOCK_SH | fcntl.LOCK_NB)
                        fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
                except BlockingIOError:
                    busy_locks.append(lock_file.name[:12])
                except OSError:
                    pass
        if not busy_locks:
            if waited:
                print(
                    f"[eval] node-cache build finished after {time.monotonic() - start:.1f}s",
                    flush=True,
                )
            return
        elapsed = time.monotonic() - start
        if elapsed >= max_wait_secs:
            print(
                f"[eval] warning: node-cache locks still busy after {elapsed:.1f}s ({busy_locks}); proceeding",
                flush=True,
            )
            return
        if not waited:
            print(
                f"[eval] waiting for in-progress DAM node-cache build ({len(busy_locks)} lock(s): {busy_locks})...",
                flush=True,
            )
            waited = True
        time.sleep(10)


def run_cmd(
    cmd: list[str], *, env: dict[str, str], timeout: int
) -> tuple[int, str, float, bool]:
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
        elapsed = time.monotonic() - t0
        return proc.returncode, proc.stdout, elapsed, False
    except subprocess.TimeoutExpired as exc:
        elapsed = time.monotonic() - t0
        out = ""
        if isinstance(exc.stdout, bytes):
            out = exc.stdout.decode("utf-8", errors="replace")
        elif isinstance(exc.stdout, str):
            out = exc.stdout
        return -1, out, elapsed, True


def parse_pnr_wirelength(pnr_output: str) -> int | None:
    m = re.search(r"Wirelength:\s*(\d+)", pnr_output)
    if m:
        return int(m.group(1))
    m = re.search(r"WL=(\d+)", pnr_output)
    if m:
        return int(m.group(1))
    return None


def parse_dam_report(out_dir: Path, sim_output: str, min_mtime: float = 0.0) -> dict:
    """Find the most recent report.json / result.json under out_dir and extract metrics."""
    candidates = []
    for name in ("report.json", "result.json"):
        for p in out_dir.rglob(name):
            try:
                if p.stat().st_mtime >= min_mtime:
                    candidates.append(p)
            except OSError:
                pass
    candidates.sort(key=lambda p: p.stat().st_mtime, reverse=True)
    for cand in candidates:
        try:
            data = json.loads(cand.read_text())
        except Exception:
            continue
        if isinstance(data, dict) and (
            "execution_cycles" in data
            or "cycles" in data
            or "offchip_read_grants" in data
            or "status" in data
        ):
            return data

    parsed: dict = {}
    for pat in (
        r'"execution_cycles"\s*:\s*(\d+)',
        r'"cycles"\s*:\s*(\d+)',
        r"total[_\s]+cycles\s*[=:]\s*(\d+)",
        r"(?:elapsed|execution)\s+cycles\s*[=:]\s*(\d+)",
    ):
        m = re.search(pat, sim_output, re.IGNORECASE)
        if m:
            parsed["execution_cycles"] = int(m.group(1))
            break
    return parsed


def load_existing_csv_meta(csv_path: Path) -> dict[int, dict]:
    """Load prior pnr_wirelength / pnr_secs per M if reusing prior PnR."""
    meta: dict[int, dict] = {}
    if not csv_path.is_file():
        return meta
    try:
        with open(csv_path, newline="") as fh:
            for row in csv.DictReader(fh):
                try:
                    m_val = int(row["sweep_value"])
                except (KeyError, ValueError):
                    continue
                meta[m_val] = {
                    "pnr_wirelength": row.get("pnr_wirelength", ""),
                    "pnr_secs": row.get("pnr_secs", ""),
                }
    except Exception:
        pass
    return meta


def write_csv(csv_path: Path, rows: list[dict]) -> None:
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    with open(csv_path, "w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=CSV_FIELDS)
        writer.writeheader()
        writer.writerows(rows)


def run_edo_sim(
    *,
    local_out_dir: Path,
    m_val: int,
    edo_socket: str,
    edo_host: str,
    edo_repo: str,
    edo_bsc_bin: str,
    edo_python: str,
    dam_max_cycles: int,
    dam_timeout_secs: int,
    min_start_cycle: int | None,
    env: dict[str, str],
) -> tuple[int, str, float, bool]:
    """Rsync step/ and compiler/ to EDO, run -e remotely, and rsync hwsim/ back."""
    remote_out_dir = f"{edo_repo}/results/step_artifact_grid4/runs/single_linear_M{m_val}"
    ssh_base = ["ssh", "-S", edo_socket, edo_host]
    rsync_rsh = f"ssh -S {shlex.quote(edo_socket)}"

    # 1. Ensure remote run dir exists and clear old hwsim/ so we pull only the fresh run
    mk_cmd = [
        *ssh_base,
        f"mkdir -p {shlex.quote(remote_out_dir)} && rm -rf {shlex.quote(remote_out_dir)}/hwsim",
    ]
    rc_mk, out_mk, _, to_mk = run_cmd(mk_cmd, env=env, timeout=60)
    if to_mk or rc_mk != 0:
        return rc_mk, f"edo mkdir failed: {out_mk}", 0.0, to_mk

    # 2. Rsync step/ (excluding bulk mocked *.npy) and compiler/ to EDO
    for sub in ("step", "compiler"):
        src = local_out_dir / sub
        if not src.is_dir():
            return 1, f"missing local {src} before rsync", 0.0, False
        rsync_up = [
            "rsync",
            "-az",
            *(["--exclude=*.npy"] if sub == "step" else []),
            "-e",
            rsync_rsh,
            f"{src}/",
            f"{edo_host}:{remote_out_dir}/{sub}/",
        ]
        rc_up, out_up, _, to_up = run_cmd(rsync_up, env=env, timeout=180)
        if to_up or rc_up != 0:
            return rc_up, f"rsync upload {sub}/ failed: {out_up}", 0.0, to_up

    # 3. Run -e on EDO (unset BLUESPECDIR to avoid broken ~/.bashrc Debian path;
    # DAM_BUILD_JOBS=16 is required to hit worktree-setup's warm node-cache key)
    env_assigns = [
        "CXX=/usr/bin/clang++",
        "DAM_BUILD_JOBS=16",
        "DAM_MOCK_TENSOR_READS=1",
        "DAM_MOCK_TENSOR_WRITES=1",
        f"DAM_OFFCHIP_READ_REFILL={READ_CREDITS}",
        f"DAM_OFFCHIP_WRITE_REFILL={WRITE_CREDITS}",
        f"DAM_OFFCHIP_REFILL_PERIOD={REFILL_PERIOD}",
    ]
    if min_start_cycle is not None:
        env_assigns.append(f"DAM_MIN_START_CYCLE={min_start_cycle}")

    edo_path = f"{edo_bsc_bin}:/home/hossfeld/.cargo/bin:/usr/bin:/bin"
    remote_sim_cmd = (
        f"unset BLUESPECDIR && export PATH={shlex.quote(edo_path)} && "
        f"cd {shlex.quote(edo_repo)} && "
        + " ".join(env_assigns)
        + f" {shlex.quote(edo_python)} scripts/run_flow.py step_artifact_single_linear -e"
        + f" --design {shlex.quote(DESIGN)}"
        + " --elasticy-backend dam --dam-scalar-bits 1"
        + f" --dam-max-cycles {dam_max_cycles}"
        + f" --dam-timeout-secs {dam_timeout_secs}"
        + f" --out-dir {shlex.quote(remote_out_dir)}"
    )
    rc_e, out_e, secs_e, timed_out_e = run_cmd(
        [*ssh_base, remote_sim_cmd],
        env=env,
        timeout=dam_timeout_secs + SUBPROC_TIMEOUT_BUFFER_SECS,
    )

    # 4. Pull hwsim/ (including hwsim/dam/run-*/report.json) back locally (clean old runs first)
    local_hwsim = local_out_dir / "hwsim"
    if local_hwsim.exists():
        shutil.rmtree(local_hwsim)
    local_hwsim.mkdir(parents=True, exist_ok=True)
    rsync_down = [
        "rsync",
        "-az",
        "-e",
        rsync_rsh,
        f"{edo_host}:{remote_out_dir}/hwsim/",
        f"{local_hwsim}/",
    ]
    run_cmd(rsync_down, env=env, timeout=120)

    return rc_e, out_e, secs_e, timed_out_e


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--m-values",
        type=int,
        nargs="+",
        default=DEFAULT_M_VALUES,
        help="M values to sweep in ascending order",
    )
    parser.add_argument(
        "--csv-path",
        type=Path,
        default=REPO_ROOT / "results" / "step_artifact_grid4" / "single_linear.csv",
    )
    parser.add_argument(
        "--runs-root",
        type=Path,
        default=REPO_ROOT / "results" / "step_artifact_grid4" / "runs",
    )
    parser.add_argument(
        "--dam-timeout-secs",
        type=int,
        default=None,
        help="DAM timeout in seconds (default: 600 with --edo, 300 locally)",
    )
    parser.add_argument(
        "--dam-max-cycles",
        type=int,
        default=DAM_MAX_CYCLES,
    )
    parser.add_argument(
        "--min-start-cycle",
        type=int,
        default=1200,
        help="DAM_MIN_START_CYCLE value (set negative to omit)",
    )
    parser.add_argument(
        "--reuse-pnr",
        action="store_true",
        help="Skip local -c/-p if compiler/graph/PackedConfigs.bsv already exists",
    )
    parser.add_argument(
        "--resume",
        action="store_true",
        help="Preserve already-completed status=ok rows from --csv-path and run only remaining M values",
    )
    parser.add_argument(
        "--pnr-only",
        action="store_true",
        help="Run ONLY local -c and -p (skip -e simulation and do not overwrite CSV)",
    )
    parser.add_argument(
        "--edo",
        action="store_true",
        help="Hybrid mode: run -c/-p locally, rsync to EDO and run -e on EDO",
    )
    parser.add_argument("--edo-socket", default=DEFAULT_EDO_SOCKET)
    parser.add_argument("--edo-host", default=DEFAULT_EDO_HOST)
    parser.add_argument("--edo-repo", default=DEFAULT_EDO_REPO)
    parser.add_argument("--edo-bsc-bin", default=DEFAULT_EDO_BSC_BIN)
    parser.add_argument("--edo-python", default=DEFAULT_EDO_PYTHON)
    args = parser.parse_args()

    dam_timeout_secs = (
        args.dam_timeout_secs
        if args.dam_timeout_secs is not None
        else (EDO_DAM_TIMEOUT_SECS if args.edo else LOCAL_DAM_TIMEOUT_SECS)
    )
    min_start_cycle = args.min_start_cycle if args.min_start_cycle >= 0 else None

    python_bin = str(REPO_ROOT / ".venv" / "bin" / "python")
    if not Path(python_bin).exists():
        python_bin = sys.executable

    base_env = os.environ.copy()
    base_env.update(
        {
            "PYO3_USE_ABI3_FORWARD_COMPATIBILITY": "1",
            "DAM_MOCK_TENSOR_READS": "1",
            "DAM_MOCK_TENSOR_WRITES": "1",
            "DAM_OFFCHIP_READ_REFILL": str(READ_CREDITS),
            "DAM_OFFCHIP_WRITE_REFILL": str(WRITE_CREDITS),
            "DAM_OFFCHIP_REFILL_PERIOD": str(REFILL_PERIOD),
        }
    )
    if min_start_cycle is not None:
        base_env["DAM_MIN_START_CYCLE"] = str(min_start_cycle)

    prior_meta = load_existing_csv_meta(args.csv_path) if args.reuse_pnr else {}
    existing_ok_rows: dict[int, dict] = {}
    if args.resume and args.csv_path.is_file():
        with open(args.csv_path, newline="") as fh:
            for prev in csv.DictReader(fh):
                try:
                    mv = int(prev["sweep_value"])
                except (KeyError, ValueError):
                    continue
                if prev.get("status") == "ok":
                    existing_ok_rows[mv] = prev
    rows: list[dict] = []
    skip_remaining_reason: str | None = None
    bsc_checked = False

    for m_val in args.m_values:
        if args.resume and not args.pnr_only and m_val in existing_ok_rows:
            rows.append(existing_ok_rows[m_val])
            print(
                f"[eval] M={m_val}: preserving completed row (cycles={existing_ok_rows[m_val]['cycles']})",
                flush=True,
            )
            continue
        shapes = f"input=[{m_val},256];weight=[256,128];output=[{m_val},128];Float32"
        tile_cfg = "m=16,k=256,n=32"
        out_dir = args.runs_root / f"single_linear_M{m_val}"
        packed_bsv = out_dir / "compiler" / "graph" / "PackedConfigs.bsv"
        pnr_meta_path = out_dir / "compiler" / "pnr_meta.json"

        row = {
            "workload": WORKLOAD,
            "sweep_param": SWEEP_PARAM,
            "sweep_value": m_val,
            "shapes": shapes,
            "tile_config": tile_cfg,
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

        if skip_remaining_reason is not None and not args.pnr_only:
            row["status"] = skip_remaining_reason
            row["notes"] = f"skipped after previous timeout"
            rows.append(row)
            write_csv(args.csv_path, rows)
            print(f"[eval] M={m_val}: {row['status']}", flush=True)
            continue

        out_dir.mkdir(parents=True, exist_ok=True)
        run_env = dict(base_env, STEP_ARTIFACT_M=str(m_val))
        secs_c = 0.0

        print(f"\n=== Single Linear M={m_val} ===", flush=True)

        if args.reuse_pnr and packed_bsv.is_file():
            print(f"[eval] M={m_val}: reusing existing {packed_bsv}", flush=True)
            if pnr_meta_path.is_file():
                try:
                    pm = json.loads(pnr_meta_path.read_text())
                    if pm.get("pnr_wirelength") is not None:
                        row["pnr_wirelength"] = pm["pnr_wirelength"]
                    if pm.get("pnr_secs") is not None:
                        row["pnr_secs"] = f"{float(pm['pnr_secs']):.2f}"
                    if pm.get("compile_secs") is not None:
                        secs_c = float(pm["compile_secs"])
                except Exception:
                    pass
            elif m_val in prior_meta:
                row["pnr_wirelength"] = prior_meta[m_val].get("pnr_wirelength", "")
                row["pnr_secs"] = prior_meta[m_val].get("pnr_secs", "")
        else:
            # 1. Compile (-c) — retry up to 3 times on transient Errno 60
            for attempt in range(1, 4):
                rc_c, out_c, secs_c, timed_out_c = run_cmd(
                    [
                        python_bin,
                        str(REPO_ROOT / "scripts" / "run_flow.py"),
                        "step_artifact_single_linear",
                        "-c",
                        "--design",
                        DESIGN,
                        "--out-dir",
                        str(out_dir),
                    ],
                    env=run_env,
                    timeout=300,
                )
                if not timed_out_c and rc_c == 0:
                    break
                if attempt < 3 and "Errno 60" in out_c:
                    print(
                        f"[eval] M={m_val}: transient Errno 60 on compile attempt {attempt}, retrying...",
                        flush=True,
                    )
                    time.sleep(2)
                    continue
                break

            if timed_out_c or rc_c != 0:
                row["status"] = "timeout" if timed_out_c else "error"
                row["notes"] = f"compile(-c) failed rc={rc_c}"
                if not args.pnr_only:
                    rows.append(row)
                    write_csv(args.csv_path, rows)
                skip_remaining_reason = "skipped_after_timeout"
                print(f"[eval] M={m_val}: compile failed (rc={rc_c})", flush=True)
                continue

            # 2. Place-and-route (-p) under Symbolica lock
            with symbolica_lock():
                rc_p, out_p, secs_p, timed_out_p = run_cmd(
                    [
                        python_bin,
                        str(REPO_ROOT / "scripts" / "run_flow.py"),
                        "step_artifact_single_linear",
                        "-p",
                        "--design",
                        DESIGN,
                        "--out-dir",
                        str(out_dir),
                    ],
                    env=run_env,
                    timeout=300,
                )

            wl = parse_pnr_wirelength(out_p)
            row["pnr_secs"] = f"{secs_p:.2f}"
            if wl is not None:
                row["pnr_wirelength"] = wl

            if timed_out_p or rc_p != 0:
                row["status"] = "timeout" if timed_out_p else "error"
                row["notes"] = f"pnr(-p) failed rc={rc_p}"
                if not args.pnr_only:
                    rows.append(row)
                    write_csv(args.csv_path, rows)
                skip_remaining_reason = "skipped_after_timeout"
                print(f"[eval] M={m_val}: pnr failed (rc={rc_p})", flush=True)
                continue

            pnr_meta_path.parent.mkdir(parents=True, exist_ok=True)
            pnr_meta_path.write_text(
                json.dumps(
                    {
                        "pnr_wirelength": wl,
                        "pnr_secs": round(secs_p, 2),
                        "compile_secs": round(secs_c, 2),
                    },
                    indent=2,
                )
                + "\n"
            )

        if args.pnr_only:
            print(
                f"[eval] M={m_val}: pnr-only OK (WL={row['pnr_wirelength']} pnr={row['pnr_secs']}s)",
                flush=True,
            )
            continue

        # 3. Simulation (-e): either EDO or local
        sim_start_ts = time.time() - 1.0
        if args.edo:
            rc_e, out_e, secs_e, timed_out_e = run_edo_sim(
                local_out_dir=out_dir,
                m_val=m_val,
                edo_socket=args.edo_socket,
                edo_host=args.edo_host,
                edo_repo=args.edo_repo,
                edo_bsc_bin=args.edo_bsc_bin,
                edo_python=args.edo_python,
                dam_max_cycles=args.dam_max_cycles,
                dam_timeout_secs=dam_timeout_secs,
                min_start_cycle=min_start_cycle,
                env=run_env,
            )
        else:
            if not bsc_checked:
                wait_for_existing_bsc()
                bsc_checked = True
            rc_e, out_e, secs_e, timed_out_e = run_cmd(
                [
                    python_bin,
                    str(REPO_ROOT / "scripts" / "run_flow.py"),
                    "step_artifact_single_linear",
                    "-e",
                    "--design",
                    DESIGN,
                    "--elasticy-backend",
                    "dam",
                    "--dam-scalar-bits",
                    "1",
                    "--dam-max-cycles",
                    str(args.dam_max_cycles),
                    "--dam-timeout-secs",
                    str(dam_timeout_secs),
                    "--out-dir",
                    str(out_dir),
                ],
                env=run_env,
                timeout=dam_timeout_secs + SUBPROC_TIMEOUT_BUFFER_SECS,
            )

        row["sim_wall_secs"] = f"{secs_e:.2f}"

        report = parse_dam_report(out_dir, out_e, min_mtime=0.0 if args.edo else sim_start_ts)
        exec_cycles = report.get("execution_cycles", report.get("cycles"))
        if exec_cycles is not None:
            row["cycles"] = int(exec_cycles)
        if "offchip_read_grants" in report and report["offchip_read_grants"] is not None:
            row["offchip_read_grants"] = int(report["offchip_read_grants"])
        if "offchip_write_grants" in report and report["offchip_write_grants"] is not None:
            row["offchip_write_grants"] = int(report["offchip_write_grants"])

        rep_status = str(report.get("status", "")).lower()
        is_timeout = (
            timed_out_e
            or rep_status == "timeout"
            or "timed out" in out_e.lower()
            or ("exceeded" in out_e.lower() and "seconds" in out_e.lower())
            or "timeout" in rep_status
        )

        if is_timeout:
            row["status"] = "timeout"
            row["notes"] = f"dam timeout (>{dam_timeout_secs}s)"
            skip_remaining_reason = "skipped_after_timeout"
        elif rc_e != 0:
            row["status"] = "error"
            tail = " | ".join(line.strip() for line in out_e.strip().splitlines()[-3:])
            row["notes"] = f"dam(-e) failed rc={rc_e}: {tail[:180]}"
            skip_remaining_reason = "skipped_after_timeout"
        elif row["cycles"] == "":
            row["status"] = "error"
            row["notes"] = "dam(-e) succeeded but execution_cycles missing from report.json"
            skip_remaining_reason = "skipped_after_timeout"
        else:
            refill_r = report.get("offchip_read_refill")
            refill_w = report.get("offchip_write_refill")
            dam_wall = report.get("wall_seconds")
            start_cyc = report.get("start_cycle")
            note_parts = []
            if args.edo:
                note_parts.append("host=edo")
            if min_start_cycle is not None:
                note_parts.append(f"min_start_cycle={min_start_cycle}")
            if start_cyc is not None:
                note_parts.append(f"start_cycle={start_cyc}")
            if secs_c > 0:
                note_parts.append(f"compile={secs_c:.2f}s")
            if dam_wall is not None:
                note_parts.append(f"dam_wall={float(dam_wall):.2f}s")
            if refill_r is not None or refill_w is not None:
                note_parts.append(f"refill={refill_r}r/{refill_w}w")
            if (refill_r is not None and int(refill_r) != READ_CREDITS) or (
                refill_w is not None and int(refill_w) != WRITE_CREDITS
            ):
                note_parts.append("REFILL_MISMATCH")
            row["status"] = "ok"
            row["notes"] = ";".join(note_parts)

        rows.append(row)
        write_csv(args.csv_path, rows)
        print(
            f"[eval] M={m_val}: status={row['status']} cycles={row['cycles']} "
            f"WL={row['pnr_wirelength']} pnr={row['pnr_secs']}s sim={row['sim_wall_secs']}s "
            f"rd_grants={row['offchip_read_grants']} wr_grants={row['offchip_write_grants']}",
            flush=True,
        )

    if not args.pnr_only:
        print(f"\n[eval] Wrote {len(rows)} rows to {args.csv_path}", flush=True)


if __name__ == "__main__":
    main()
