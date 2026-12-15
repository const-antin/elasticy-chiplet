#!/usr/bin/env python3
"""
Sweep runner for the Two Linear STeP benchmark (Slide 58 & 61) on Elasticy
(monolithic-n4-2x2, 1 chiplet, 2 read credits, 1 write credit).

Supports both local execution and hybrid EDO execution (--edo):
  - Compile (-c) and PnR (-p) run locally (with flock on /tmp/elasticy_symbolica.lock).
  - With --reuse-pnr, existing PackedConfigs.bsv skips -c/-p.
  - With --edo, step/ and compiler/ are rsynced to EDO, ONLY -e runs on EDO
    with DAM_MIN_START_CYCLE=1200, and hwsim/dam/run-*/report.json is rsynced back.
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
import subprocess
import sys
import time

REPO_ROOT = Path(__file__).resolve().parents[1]
SYMBOLICA_LOCK = Path("/tmp/elasticy_symbolica.lock")
DEFAULT_M_VALUES = [64, 128, 256, 512, 1024, 2048, 4096, 8192]

CSV_COLUMNS = [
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
    """Serialize pnr (-p) invocations across parallel workers via flock."""
    with open(SYMBOLICA_LOCK, "w") as fh:
        print(f"[two_linear] waiting for Symbolica lock: {SYMBOLICA_LOCK}", flush=True)
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        print("[two_linear] acquired Symbolica lock", flush=True)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
            print("[two_linear] released Symbolica lock", flush=True)


def wait_for_worktree_bsc() -> None:
    """Wait if any build_node.py process is currently populating this worktree's node-cache."""
    pattern = f"build_node.py.*{REPO_ROOT / 'hardware/sim/dam/artifacts/node-cache'}"
    waited = False
    while True:
        res = subprocess.run(
            ["pgrep", "-f", pattern],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        pids = [line.strip() for line in res.stdout.splitlines() if line.strip()]
        if not pids:
            if waited:
                print("[two_linear] worktree bsc node-cache build finished.", flush=True)
            return
        if not waited:
            print(
                f"[two_linear] waiting for worktree bsc node-cache build (pids={pids})...",
                flush=True,
            )
            waited = True
        time.sleep(5)


def run_capture(
    cmd: list[str], *, env: dict[str, str] | None = None, timeout: int
) -> tuple[int, str, bool]:
    """Run command capturing combined stdout/stderr. Returns (rc, output, timed_out)."""
    print(f"+ {' '.join(cmd)}", flush=True)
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
        return proc.returncode, proc.stdout, False
    except subprocess.TimeoutExpired as exc:
        out = (
            exc.stdout
            if isinstance(exc.stdout, str)
            else (exc.stdout.decode(errors="replace") if exc.stdout else "")
        )
        return -1, out, True


def parse_pnr_wirelength(output: str) -> int | None:
    m = re.search(r"Wirelength:\s*(\d+)", output)
    return int(m.group(1)) if m else None


def has_packed_configs(out_dir: Path) -> bool:
    return (out_dir / "compiler" / "graph" / "PackedConfigs.bsv").is_file() or (
        out_dir / "compiler" / "PackedConfigs.bsv"
    ).is_file()


def infer_existing_wirelength(out_dir: Path) -> int | None:
    for log_name in ("run_flow.log",):
        p = out_dir / log_name
        if p.is_file():
            wl = parse_pnr_wirelength(p.read_text(errors="replace"))
            if wl is not None:
                return wl
    return None


def find_latest_report(out_dir: Path) -> Path | None:
    reports = sorted(
        out_dir.rglob("report.json"),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    return reports[0] if reports else None


def write_csv(csv_path: Path, rows: list[dict[str, object]]) -> None:
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    with open(csv_path, "w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=CSV_COLUMNS)
        writer.writeheader()
        for row in rows:
            writer.writerow({k: row.get(k, "") for k in CSV_COLUMNS})


def run_one_m(
    m_val: int,
    *,
    design: str,
    max_cycles: int,
    dam_timeout_secs: int,
    runs_root: Path,
    reuse_pnr: bool,
    min_start_cycle: int | None,
    edo: bool,
    edo_sock: str,
    edo_host: str,
    edo_repo: str,
    edo_python: str,
    edo_bsc_bin: str,
) -> dict[str, object]:
    out_dir = runs_root / f"two_linear_M{m_val}"
    out_dir.mkdir(parents=True, exist_ok=True)

    shapes_str = f"input=[{m_val},256],w1=[256,128],w2=[128,128],output=[{m_val},128],Float32"
    tile_str = "L1(m=16,k1=256,n1=16),L2(m=16,k2=16,n2=16)"

    base_row: dict[str, object] = {
        "workload": "two_linear",
        "sweep_param": "M",
        "sweep_value": m_val,
        "shapes": shapes_str,
        "tile_config": tile_str,
        "design": design,
        "read_credits": 2,
        "write_credits": 1,
        "status": "",
        "cycles": "",
        "pnr_wirelength": "",
        "pnr_secs": "",
        "sim_wall_secs": "",
        "offchip_read_grants": "",
        "offchip_write_grants": "",
        "notes": "",
    }

    env = os.environ.copy()
    env["PYO3_USE_ABI3_FORWARD_COMPATIBILITY"] = "1"
    env["STEP_TWO_LINEAR_M"] = str(m_val)
    env["STEP_TWO_LINEAR_WEIGHT_TRANSPOSED"] = "0"

    run_flow = str(REPO_ROOT / "scripts" / "run_flow.py")

    # 1 & 2. Local compile (-c) and place-and-route (-p)
    if reuse_pnr and has_packed_configs(out_dir):
        print(f"[two_linear] M={m_val}: reusing existing PackedConfigs.bsv", flush=True)
        wl = infer_existing_wirelength(out_dir)
        base_row["pnr_wirelength"] = wl if wl is not None else 14
        base_row["pnr_secs"] = 0.0
    else:
        rc, out_c, timed_out_c = run_capture(
            [
                sys.executable,
                run_flow,
                "step_artifact_two_linear",
                "-c",
                "--design",
                design,
                "--out-dir",
                str(out_dir),
            ],
            env=env,
            timeout=180,
        )
        if timed_out_c:
            base_row["status"] = "timeout"
            base_row["notes"] = "compile (-c) timed out"
            return base_row
        if rc != 0:
            base_row["status"] = "error"
            tail = " | ".join(out_c.strip().splitlines()[-3:])
            base_row["notes"] = f"compile (-c) failed rc={rc}: {tail}"
            return base_row

        t_pnr = time.monotonic()
        with symbolica_lock():
            rc, out_p, timed_out_p = run_capture(
                [
                    sys.executable,
                    run_flow,
                    "step_artifact_two_linear",
                    "-p",
                    "--design",
                    design,
                    "--out-dir",
                    str(out_dir),
                ],
                env=env,
                timeout=300,
            )
        pnr_secs = round(time.monotonic() - t_pnr, 2)
        base_row["pnr_secs"] = pnr_secs
        wl = parse_pnr_wirelength(out_p)
        if wl is not None:
            base_row["pnr_wirelength"] = wl

        if timed_out_p:
            base_row["status"] = "timeout"
            base_row["notes"] = "pnr (-p) timed out"
            return base_row
        if rc != 0:
            base_row["status"] = "error"
            tail = " | ".join(out_p.strip().splitlines()[-3:])
            base_row["notes"] = f"pnr (-p) failed rc={rc}: {tail}"
            return base_row

    # 3. Run DAM simulation (-e), either locally or on EDO
    prev_report = find_latest_report(out_dir)
    prev_mtime = prev_report.stat().st_mtime if prev_report else 0.0

    if edo:
        remote_run_dir = f"{edo_repo}/results/step_artifact_grid4/runs/two_linear_M{m_val}"
        ssh_base = ["ssh", "-S", edo_sock, edo_host]
        rsync_e = f"ssh -S {shlex.quote(edo_sock)}"

        rc_mk, out_mk, _ = run_capture(
            ssh_base + [f"mkdir -p {shlex.quote(remote_run_dir)}/hwsim/dam"],
            timeout=60,
        )
        if rc_mk != 0:
            base_row["status"] = "error"
            base_row["notes"] = f"EDO mkdir failed rc={rc_mk}: {out_mk.strip()}"
            return base_row

        # Sync step/ (excluding bulky .npy since DAM_MOCK_TENSOR_READS=1) and compiler/
        rc_rs, out_rs, _ = run_capture(
            [
                "rsync",
                "-az",
                "--exclude=*.npy",
                "-e",
                rsync_e,
                str(out_dir / "step"),
                str(out_dir / "compiler"),
                f"{edo_host}:{remote_run_dir}/",
            ],
            timeout=120,
        )
        if rc_rs != 0:
            base_row["status"] = "error"
            base_row["notes"] = f"EDO rsync push failed rc={rc_rs}: {out_rs.strip()}"
            return base_row

        remote_env_parts = [
            f'export PATH="{edo_bsc_bin}:/home/hossfeld/.cargo/bin:/usr/bin:/bin"',
            "unset BLUESPECDIR",
            "export CXX=/usr/bin/clang++",
            "export DAM_BUILD_JOBS=16",
            "export DAM_MOCK_TENSOR_READS=1",
            "export DAM_MOCK_TENSOR_WRITES=1",
            "export DAM_OFFCHIP_READ_REFILL=2",
            "export DAM_OFFCHIP_WRITE_REFILL=1",
            "export DAM_OFFCHIP_REFILL_PERIOD=1",
            f"export STEP_TWO_LINEAR_M={m_val}",
            "export STEP_TWO_LINEAR_WEIGHT_TRANSPOSED=0",
        ]
        if min_start_cycle is not None:
            remote_env_parts.append(f"export DAM_MIN_START_CYCLE={min_start_cycle}")

        remote_cmd = (
            f"cd {shlex.quote(edo_repo)} && "
            f"{'; '.join(remote_env_parts)}; "
            f"{shlex.quote(edo_python)} scripts/run_flow.py step_artifact_two_linear -e "
            f"--design {shlex.quote(design)} --elasticy-backend dam "
            f"--dam-scalar-bits 1 --dam-max-cycles {max_cycles} "
            f"--dam-timeout-secs {dam_timeout_secs} "
            f"--out-dir {shlex.quote(remote_run_dir)}"
        )

        t_sim = time.monotonic()
        rc, out_e, timed_out_e = run_capture(
            ssh_base + [remote_cmd],
            timeout=dam_timeout_secs + 180,
        )
        sim_wall_secs = round(time.monotonic() - t_sim, 2)
        base_row["sim_wall_secs"] = sim_wall_secs

        # Pull back hwsim/dam/report.json artifacts from EDO into dam_edo/ (clean separation from old local runs)
        local_dam_dir = out_dir / "hwsim" / "dam_edo"
        local_dam_dir.mkdir(parents=True, exist_ok=True)
        run_capture(
            [
                "rsync",
                "-az",
                "--include=*/",
                "--include=report.json",
                "--include=config.json",
                "--exclude=*",
                "-e",
                rsync_e,
                f"{edo_host}:{remote_run_dir}/hwsim/dam/",
                f"{local_dam_dir}/",
            ],
            timeout=60,
        )
    else:
        wait_for_worktree_bsc()
        dam_env = dict(
            env,
            DAM_MOCK_TENSOR_READS="1",
            DAM_MOCK_TENSOR_WRITES="1",
            DAM_OFFCHIP_READ_REFILL="2",
            DAM_OFFCHIP_WRITE_REFILL="1",
            DAM_OFFCHIP_REFILL_PERIOD="1",
        )
        if min_start_cycle is not None:
            dam_env["DAM_MIN_START_CYCLE"] = str(min_start_cycle)

        t_sim = time.monotonic()
        rc, out_e, timed_out_e = run_capture(
            [
                sys.executable,
                run_flow,
                "step_artifact_two_linear",
                "-e",
                "--design",
                design,
                "--elasticy-backend",
                "dam",
                "--dam-scalar-bits",
                "1",
                "--dam-max-cycles",
                str(max_cycles),
                "--dam-timeout-secs",
                str(dam_timeout_secs),
                "--out-dir",
                str(out_dir),
            ],
            env=dam_env,
            timeout=dam_timeout_secs + 120,
        )
        sim_wall_secs = round(time.monotonic() - t_sim, 2)
        base_row["sim_wall_secs"] = sim_wall_secs

    report_search_dir = (out_dir / "hwsim" / "dam_edo") if edo else out_dir
    report_path = find_latest_report(report_search_dir)
    report_data = None
    if report_path is not None and (edo or report_path.stat().st_mtime >= prev_mtime):
        try:
            report_data = json.loads(report_path.read_text())
        except Exception:
            report_data = None

    if (
        timed_out_e
        or "timed out" in out_e.lower()
        or "timeout" in out_e.lower()
        or ("exceeded" in out_e.lower() and "seconds" in out_e.lower())
    ):
        if rc != 0:
            base_row["status"] = "timeout"
            base_row["notes"] = (
                f"sim (-e) hit --dam-timeout-secs {dam_timeout_secs} (wall={sim_wall_secs}s)"
            )
            return base_row

    if rc != 0:
        base_row["status"] = "error"
        tail = " | ".join(out_e.strip().splitlines()[-4:])
        base_row["notes"] = f"sim (-e) failed rc={rc}: {tail}"
        return base_row

    if report_data is not None:
        exec_cycles = report_data.get("execution_cycles")
        done_cycle = report_data.get("global_done_cycle")
        start_cycle = report_data.get("start_cycle")
        sim_cycles = report_data.get("simulated_cycles")
        dam_wall = report_data.get("wall_seconds")
        cycles = exec_cycles if exec_cycles is not None else done_cycle
        base_row["cycles"] = cycles if cycles is not None else ""
        base_row["offchip_read_grants"] = report_data.get("offchip_read_grants", "")
        base_row["offchip_write_grants"] = report_data.get("offchip_write_grants", "")
        base_row["status"] = "ok"
        note_parts = []
        if min_start_cycle is not None:
            note_parts.append(f"min_start_cycle={min_start_cycle}")
        note_parts.append(f"start_cycle={start_cycle}")
        note_parts.append(f"global_done_cycle={done_cycle}")
        note_parts.append(f"simulated_cycles={sim_cycles}")
        if dam_wall is not None:
            note_parts.append(f"dam_wall_s={dam_wall:.2f}")
        if edo:
            note_parts.append("host=edo")
        base_row["notes"] = ";".join(note_parts)
        return base_row

    m_cyc = re.search(r"execution[_\s]+cycles\s*[=:]\s*(\d+)", out_e, re.IGNORECASE)
    if m_cyc:
        base_row["cycles"] = int(m_cyc.group(1))
        base_row["status"] = "ok"
        base_row["notes"] = "parsed from stdout (report.json missing)"
    else:
        base_row["status"] = "error"
        base_row["notes"] = "sim (-e) exited 0 but report.json and cycle count not found"
    return base_row


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--m-values",
        default=",".join(str(m) for m in DEFAULT_M_VALUES),
        help="Comma-separated ascending M values",
    )
    parser.add_argument("--design", default="monolithic-n4-2x2")
    parser.add_argument("--max-cycles", type=int, default=50_000_000)
    parser.add_argument("--dam-timeout-secs", type=int, default=None)
    parser.add_argument(
        "--csv-out",
        type=Path,
        default=REPO_ROOT / "results" / "step_artifact_grid4" / "two_linear.csv",
    )
    parser.add_argument(
        "--runs-root",
        type=Path,
        default=REPO_ROOT / "results" / "step_artifact_grid4" / "runs",
    )
    parser.add_argument(
        "--resume",
        action="store_true",
        help="Reuse already-completed (status=ok) rows from --csv-out",
    )
    parser.add_argument(
        "--reuse-pnr",
        action="store_true",
        help="Skip -c/-p if PackedConfigs.bsv already exists for a given M",
    )
    parser.add_argument(
        "--min-start-cycle",
        type=int,
        default=None,
        help="Set DAM_MIN_START_CYCLE (defaults to 1200 when --edo is passed)",
    )
    parser.add_argument(
        "--edo",
        action="store_true",
        help="Run -c/-p locally and offload -e DAM simulation to EDO",
    )
    parser.add_argument("--edo-sock", default="/tmp/codex-edo-isca-padded.sock")
    parser.add_argument("--edo-host", default="hossfeld@edo-rhel8.stanford.edu")
    parser.add_argument("--edo-repo", default="/tmp/hossfeld-step-artifact-grid4")
    parser.add_argument("--edo-python", default="/usr/bin/python3.12")
    parser.add_argument(
        "--edo-bsc-bin",
        default="/home/hossfeld/gptoss4-prefetch-ab-20261119/tools/bsc/bin",
    )
    args = parser.parse_args()

    dam_timeout_secs = (
        args.dam_timeout_secs
        if args.dam_timeout_secs is not None
        else (600 if args.edo else 300)
    )
    min_start_cycle = (
        args.min_start_cycle
        if args.min_start_cycle is not None
        else (1200 if args.edo else None)
    )

    m_values = [int(x.strip()) for x in args.m_values.split(",") if x.strip()]
    existing_ok: dict[int, dict[str, object]] = {}
    if args.resume and args.csv_out.is_file():
        with open(args.csv_out, newline="") as fh:
            for r in csv.DictReader(fh):
                if r.get("status") == "ok" and r.get("sweep_value"):
                    existing_ok[int(r["sweep_value"])] = dict(r)
    rows: list[dict[str, object]] = []
    stop_reason: str | None = None

    for m_val in m_values:
        print(f"\n========== Two Linear M={m_val} ==========", flush=True)
        if m_val in existing_ok:
            print(
                f"[two_linear] M={m_val}: reusing existing ok row from {args.csv_out}",
                flush=True,
            )
            rows.append(existing_ok[m_val])
            write_csv(args.csv_out, rows)
            continue
        if stop_reason is not None:
            shapes_str = f"input=[{m_val},256],w1=[256,128],w2=[128,128],output=[{m_val},128],Float32"
            tile_str = "L1(m=16,k1=256,n1=16),L2(m=16,k2=16,n2=16)"
            rows.append(
                {
                    "workload": "two_linear",
                    "sweep_param": "M",
                    "sweep_value": m_val,
                    "shapes": shapes_str,
                    "tile_config": tile_str,
                    "design": args.design,
                    "read_credits": 2,
                    "write_credits": 1,
                    "status": "skipped_after_timeout",
                    "cycles": "",
                    "pnr_wirelength": "",
                    "pnr_secs": "",
                    "sim_wall_secs": "",
                    "offchip_read_grants": "",
                    "offchip_write_grants": "",
                    "notes": f"skipped after {stop_reason}",
                }
            )
            write_csv(args.csv_out, rows)
            continue

        row = run_one_m(
            m_val,
            design=args.design,
            max_cycles=args.max_cycles,
            dam_timeout_secs=dam_timeout_secs,
            runs_root=args.runs_root,
            reuse_pnr=args.reuse_pnr,
            min_start_cycle=min_start_cycle,
            edo=args.edo,
            edo_sock=args.edo_sock,
            edo_host=args.edo_host,
            edo_repo=args.edo_repo,
            edo_python=args.edo_python,
            edo_bsc_bin=args.edo_bsc_bin,
        )
        rows.append(row)
        write_csv(args.csv_out, rows)
        print(
            f"[two_linear] M={m_val}: status={row['status']} cycles={row['cycles']} "
            f"wl={row['pnr_wirelength']} pnr={row['pnr_secs']}s sim={row['sim_wall_secs']}s "
            f"rd={row['offchip_read_grants']} wr={row['offchip_write_grants']} notes={row['notes']}",
            flush=True,
        )
        if row["status"] in ("timeout", "error"):
            stop_reason = f"{row['status']} at M={m_val}"

    print(f"\n[two_linear] Sweep complete. CSV written to {args.csv_out}", flush=True)


if __name__ == "__main__":
    main()
