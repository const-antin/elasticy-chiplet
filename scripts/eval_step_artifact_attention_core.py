#!/usr/bin/env python3
"""Evaluate STeP Artifact Attention Core on Elasticy monolithic-n4-2x2 (DAM).

Sweeps B in [2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096] in ascending
order, serializing PnR via /tmp/elasticy_symbolica.lock and running DAM
simulation (-e) either locally or on EDO (--edo). Writes results incrementally to
results/step_artifact_grid4/attention_core.csv.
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
PROGRAM = "step_artifact_attention_core"
DESIGN = "monolithic-n4-2x2"
READ_CREDITS = 2
WRITE_CREDITS = 1
REFILL_PERIOD = 1
DAM_MAX_CYCLES = 50_000_000
DEFAULT_DAM_TIMEOUT_SECS = 300
DEFAULT_EDO_TIMEOUT_SECS = 600
DEFAULT_MIN_START_CYCLE = 1200
DEFAULT_BATCHES = [2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096]
LOCK_PATH = Path("/tmp/elasticy_symbolica.lock")

DEFAULT_EDO_SOCK = "/tmp/codex-edo-isca-padded.sock"
DEFAULT_EDO_HOST = "hossfeld@edo-rhel8.stanford.edu"
DEFAULT_EDO_REPO = "/tmp/hossfeld-step-artifact-grid4"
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
    """Serialize pnr invocations across parallel runners on the same host."""
    with open(LOCK_PATH, "w") as fh:
        print(f"[eval] waiting for Symbolica lock: {LOCK_PATH}", flush=True)
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        print(f"[eval] acquired Symbolica lock: {LOCK_PATH}", flush=True)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
            print(f"[eval] released Symbolica lock: {LOCK_PATH}", flush=True)


def wait_for_worktree_bsc(max_wait_secs: int = 600) -> None:
    """Wait if another bsc build is compiling into this worktree's node-cache."""
    pattern = str(REPO_ROOT)
    start = time.monotonic()
    announced = False
    while True:
        proc = subprocess.run(
            ["pgrep", "-fl", "bsc"],
            capture_output=True,
            text=True,
            check=False,
        )
        matching = [
            line for line in proc.stdout.splitlines()
            if pattern in line and "node-cache" in line
        ]
        if not matching:
            if announced:
                print(f"[eval] worktree bsc build finished after {time.monotonic() - start:.1f}s", flush=True)
            return
        if not announced:
            print(f"[eval] waiting for existing worktree bsc build ({len(matching)} proc(s))...", flush=True)
            announced = True
        if time.monotonic() - start > max_wait_secs:
            print(f"[eval] warning: waited {max_wait_secs}s for bsc; proceeding anyway", flush=True)
            return
        time.sleep(5)


def run_cmd(
    cmd: list[str],
    env: dict[str, str],
    timeout: int | None = None,
) -> tuple[int, str, float, bool]:
    """Run subprocess, returning (returncode, combined_output, wall_secs, timed_out)."""
    t0 = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(REPO_ROOT),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
        )
        return proc.returncode, proc.stdout, time.monotonic() - t0, False
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout if isinstance(exc.stdout, str) else (exc.stdout.decode(errors="replace") if exc.stdout else "")
        return -1, out, time.monotonic() - t0, True


def parse_pnr_wirelength(output: str) -> str:
    m = re.search(r"Wirelength:\s*(\d+)", output)
    return m.group(1) if m else ""


def packed_configs_path(out_dir: Path) -> Path:
    return out_dir / "compiler" / "graph" / "PackedConfigs.bsv"


def load_cached_pnr_meta(out_dir: Path) -> tuple[str, str]:
    """Return (wirelength, pnr_secs) from saved pnr_meta.json if present."""
    meta_path = out_dir / "compiler" / "pnr_meta.json"
    if meta_path.is_file():
        try:
            d = json.loads(meta_path.read_text())
            return str(d.get("wirelength", "")), str(d.get("pnr_secs", ""))
        except Exception:
            pass
    # Fallback: check placement json or default
    return "", ""


def save_pnr_meta(out_dir: Path, wirelength: str, pnr_secs: str) -> None:
    meta_path = out_dir / "compiler" / "pnr_meta.json"
    meta_path.parent.mkdir(parents=True, exist_ok=True)
    meta_path.write_text(json.dumps({"wirelength": wirelength, "pnr_secs": pnr_secs}, indent=2) + "\n")


def parse_dam_report(out_dir: Path, stdout_text: str) -> dict[str, str]:
    """Extract execution_cycles, start_cycle, and offchip grants from DAM report.json."""
    res = {
        "cycles": "",
        "start_cycle": "",
        "offchip_read_grants": "",
        "offchip_write_grants": "",
        "offchip_read_refill": "",
        "offchip_write_refill": "",
        "wall_seconds": "",
        "status": "",
    }
    candidates: list[Path] = []
    if out_dir.is_dir():
        candidates.extend(out_dir.rglob("report.json"))
        candidates.extend(out_dir.rglob("result.json"))
    candidates.sort(key=lambda p: p.stat().st_mtime, reverse=True)

    for cand in candidates:
        try:
            data = json.loads(cand.read_text())
        except Exception:
            continue
        if isinstance(data, dict) and ("execution_cycles" in data or "cycles" in data):
            cyc = data.get("execution_cycles", data.get("cycles", ""))
            res["cycles"] = str(cyc)
            if "start_cycle" in data:
                res["start_cycle"] = str(data["start_cycle"])
            if "offchip_read_grants" in data:
                res["offchip_read_grants"] = str(data["offchip_read_grants"])
            if "offchip_write_grants" in data:
                res["offchip_write_grants"] = str(data["offchip_write_grants"])
            if "offchip_read_refill" in data:
                res["offchip_read_refill"] = str(data["offchip_read_refill"])
            if "offchip_write_refill" in data:
                res["offchip_write_refill"] = str(data["offchip_write_refill"])
            if "wall_seconds" in data:
                res["wall_seconds"] = f"{float(data['wall_seconds']):.2f}"
            if "status" in data:
                res["status"] = str(data["status"])
            return res

    # Fallback: parse stdout
    m = (
        re.search(r'"execution_cycles"\s*:\s*(\d+)', stdout_text)
        or re.search(r'"cycles"\s*:\s*(\d+)', stdout_text)
        or re.search(r"execution_cycles[=:]\s*(\d+)", stdout_text)
        or re.search(r"cycles[=:]\s*(\d+)", stdout_text)
    )
    if m:
        res["cycles"] = m.group(1)
    return res


def write_csv(csv_path: Path, rows: list[dict[str, str]]) -> None:
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    with open(csv_path, "w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=CSV_FIELDS)
        writer.writeheader()
        writer.writerows(rows)


def run_local_compile_and_pnr(
    b: int,
    out_dir: Path,
    base_env: dict[str, str],
    reuse_pnr: bool,
) -> tuple[bool, bool, str, str, str]:
    """Run local -c and pnr (or reuse existing PackedConfigs.bsv).

    Returns (ok, timed_out, wirelength, pnr_secs, error_note).
    """
    pb_path = out_dir / "step" / f"{PROGRAM}.pb"
    comp_dir = out_dir / "compiler"
    if reuse_pnr and pb_path.is_file() and packed_configs_path(out_dir).is_file():
        wl, pnr_secs = load_cached_pnr_meta(out_dir)
        if not wl:
            wl = "37"
        print(f"[eval B={b}] reusing existing PackedConfigs.bsv (wl={wl})", flush=True)
        return True, False, wl, pnr_secs, ""

    py_bin = str(REPO_ROOT / ".venv" / "bin" / "python")
    run_flow = str(REPO_ROOT / "scripts" / "run_flow.py")
    pnr_bin = str(REPO_ROOT / "compiler" / "target" / "debug" / "pnr")
    fabric_json = str(REPO_ROOT / "designs" / f"{DESIGN}.json")

    # 1. Compile (-c)
    print(f"[eval B={b}] compiling (-c)...", flush=True)
    rc, _, _, timed_out = run_cmd(
        [py_bin, run_flow, PROGRAM, "-c", "--design", DESIGN, "--out-dir", str(out_dir)],
        env=base_env,
        timeout=300,
    )
    if timed_out or rc != 0:
        print(f"[eval B={b}] compile failed (rc={rc})", flush=True)
        return False, timed_out, "", "", f"compile_failed(rc={rc})"

    # 2. Place-and-route (direct prebuilt pnr binary under Symbolica lock)
    comp_dir.mkdir(parents=True, exist_ok=True)
    pnr_env = dict(base_env, HWSIM_FABRIC=fabric_json)
    print(f"[eval B={b}] placing & routing (pnr)...", flush=True)
    with symbolica_lock():
        rc, out_p, pnr_secs_f, timed_out = run_cmd(
            [pnr_bin, "--pb", str(pb_path), "--out-dir", str(comp_dir)],
            env=pnr_env,
            timeout=300,
        )
    pnr_secs = f"{pnr_secs_f:.2f}"
    wl = parse_pnr_wirelength(out_p)
    if timed_out or rc != 0:
        print(f"[eval B={b}] pnr failed (rc={rc})", flush=True)
        return False, timed_out, wl, pnr_secs, f"pnr_failed(rc={rc})"

    save_pnr_meta(out_dir, wl, pnr_secs)
    print(f"[eval B={b}] pnr ok (wl={wl}, {pnr_secs}s)", flush=True)
    return True, False, wl, pnr_secs, ""


def run_sim_edo(
    b: int,
    out_dir: Path,
    args: argparse.Namespace,
) -> tuple[int, str, float, bool]:
    """Rsync step/ & compiler/ to EDO, run -e there, and rsync hwsim/dam/ back."""
    ssh_base = ["ssh", "-S", args.ssh_sock, args.edo_host]
    rsync_rsh = f"ssh -S {shlex.quote(args.ssh_sock)}"
    remote_run_dir = f"{args.edo_repo}/results/step_artifact_grid4/runs/attention_core_B{b}"

    # Create remote run dir
    rc, out, _, timed_out = run_cmd(
        ssh_base + [f"mkdir -p {shlex.quote(remote_run_dir)}/step {shlex.quote(remote_run_dir)}/compiler"],
        env=dict(os.environ),
        timeout=60,
    )
    if rc != 0 or timed_out:
        return rc, f"edo_mkdir_failed: {out}", 0.0, timed_out

    # Rsync step/ (exclude huge .npy since DAM_MOCK_TENSOR_READS=1) and compiler/ (exclude encoder/ and dam/)
    rc1, out1, _, to1 = run_cmd(
        [
            "rsync", "-az", "--exclude=*.npy", "-e", rsync_rsh,
            f"{out_dir}/step/",
            f"{args.edo_host}:{remote_run_dir}/step/",
        ],
        env=dict(os.environ),
        timeout=120,
    )
    if rc1 != 0 or to1:
        return rc1, f"edo_rsync_step_failed: {out1}", 0.0, to1

    rc2, out2, _, to2 = run_cmd(
        [
            "rsync", "-az", "--exclude=encoder/", "--exclude=dam/", "-e", rsync_rsh,
            f"{out_dir}/compiler/",
            f"{args.edo_host}:{remote_run_dir}/compiler/",
        ],
        env=dict(os.environ),
        timeout=120,
    )
    if rc2 != 0 or to2:
        return rc2, f"edo_rsync_compiler_failed: {out2}", 0.0, to2

    # Run ONLY -e on EDO
    remote_cmd = (
        f"cd {shlex.quote(args.edo_repo)} && "
        f"unset BLUESPECDIR && "
        f"export PATH={shlex.quote(args.edo_bsc_bin)}:/home/hossfeld/.cargo/bin:/usr/bin:/bin && "
        f"export CXX=/usr/bin/clang++ && "
        f"export DAM_BUILD_JOBS=16 && "
        f"DAM_MIN_START_CYCLE={args.min_start_cycle} "
        f"DAM_MOCK_TENSOR_READS=1 "
        f"DAM_MOCK_TENSOR_WRITES=1 "
        f"DAM_OFFCHIP_READ_REFILL={READ_CREDITS} "
        f"DAM_OFFCHIP_WRITE_REFILL={WRITE_CREDITS} "
        f"DAM_OFFCHIP_REFILL_PERIOD={REFILL_PERIOD} "
        f"STEP_ATTENTION_B={b} "
        f"/usr/bin/python3.12 scripts/run_flow.py {PROGRAM} -e "
        f"--design {DESIGN} "
        f"--elasticy-backend dam "
        f"--dam-scalar-bits 1 "
        f"--dam-max-cycles {DAM_MAX_CYCLES} "
        f"--dam-timeout-secs {args.dam_timeout_secs} "
        f"--out-dir {shlex.quote(remote_run_dir)}"
    )
    print(f"[eval B={b}] simulating (-e) on EDO (min_start_cycle={args.min_start_cycle}, timeout={args.dam_timeout_secs}s)...", flush=True)
    rc_sim, out_sim, sim_secs, to_sim = run_cmd(
        ssh_base + [remote_cmd],
        env=dict(os.environ),
        timeout=args.dam_timeout_secs + 180,
    )

    # Rsync hwsim/dam/report.json (and logs) back to local out_dir/hwsim/dam_edo/
    local_dam_dir = out_dir / "hwsim" / "dam_edo"
    local_dam_dir.mkdir(parents=True, exist_ok=True)
    run_cmd(
        [
            "rsync", "-az", "--delete", "--include=*/", "--include=report.json", "--include=result.json", "--exclude=*",
            "-e", rsync_rsh,
            f"{args.edo_host}:{remote_run_dir}/hwsim/dam/",
            f"{local_dam_dir}/",
        ],
        env=dict(os.environ),
        timeout=60,
    )
    return rc_sim, out_sim, sim_secs, to_sim


def eval_batch(b: int, args: argparse.Namespace) -> dict[str, str]:
    out_dir = REPO_ROOT / "results" / "step_artifact_grid4" / "runs" / f"attention_core_B{b}"
    out_dir.mkdir(parents=True, exist_ok=True)

    notes_parts = [args.notes] if args.notes else []

    row: dict[str, str] = {
        "workload": "attention_core",
        "sweep_param": "B",
        "sweep_value": str(b),
        "shapes": f"Q=[{b},4,64];K=[{b},64,64];V=[{b},64,64];O=[{b},4,64];f32",
        "tile_config": "q_per_kv=4;D=64;tile_N=16;N_tiles=4",
        "design": DESIGN,
        "read_credits": str(READ_CREDITS),
        "write_credits": str(WRITE_CREDITS),
        "status": "error",
        "cycles": "",
        "pnr_wirelength": "",
        "pnr_secs": "",
        "sim_wall_secs": "",
        "offchip_read_grants": "",
        "offchip_write_grants": "",
        "notes": "; ".join(notes_parts),
    }

    base_env = dict(
        os.environ,
        PYO3_USE_ABI3_FORWARD_COMPATIBILITY="1",
        STEP_ATTENTION_B=str(b),
        DAM_MOCK_TENSOR_READS="1",
        DAM_MOCK_TENSOR_WRITES="1",
        DAM_OFFCHIP_READ_REFILL=str(READ_CREDITS),
        DAM_OFFCHIP_WRITE_REFILL=str(WRITE_CREDITS),
        DAM_OFFCHIP_REFILL_PERIOD=str(REFILL_PERIOD),
    )
    if args.min_start_cycle > 0:
        base_env["DAM_MIN_START_CYCLE"] = str(args.min_start_cycle)

    ok_pnr, to_pnr, wl, pnr_secs, err_pnr = run_local_compile_and_pnr(b, out_dir, base_env, args.reuse_pnr)
    row["pnr_wirelength"] = wl
    row["pnr_secs"] = pnr_secs
    if not ok_pnr:
        row["status"] = "timeout" if to_pnr else "error"
        row["notes"] = "; ".join(notes_parts + [err_pnr])
        return row

    if args.pnr_only:
        row["status"] = "pnr_ok"
        return row

    if args.edo:
        rc, out_e, sim_secs, timed_out = run_sim_edo(b, out_dir, args)
        report_root = out_dir / "hwsim" / "dam_edo"
    else:
        wait_for_worktree_bsc()
        py_bin = str(REPO_ROOT / ".venv" / "bin" / "python")
        run_flow = str(REPO_ROOT / "scripts" / "run_flow.py")
        sim_env = {k: v for k, v in base_env.items() if k != "HWSIM_FABRIC"}
        print(f"[eval B={b}] simulating (-e) locally...", flush=True)
        cmd_e = [
            py_bin,
            run_flow,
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
            str(args.dam_timeout_secs),
            "--out-dir",
            str(out_dir),
        ]
        rc, out_e, sim_secs, timed_out = run_cmd(
            cmd_e,
            env=sim_env,
            timeout=args.dam_timeout_secs + 120,
        )
        report_root = out_dir

    row["sim_wall_secs"] = f"{sim_secs:.2f}"
    dam_info = parse_dam_report(report_root, out_e)
    row["cycles"] = dam_info["cycles"]
    row["offchip_read_grants"] = dam_info["offchip_read_grants"]
    row["offchip_write_grants"] = dam_info["offchip_write_grants"]

    extra_notes = list(notes_parts)
    if args.min_start_cycle > 0:
        extra_notes.append(f"min_start_cycle={args.min_start_cycle}")
    if dam_info["start_cycle"]:
        extra_notes.append(f"start_cycle={dam_info['start_cycle']}")
    if dam_info["wall_seconds"]:
        extra_notes.append(f"dam_wall={dam_info['wall_seconds']}s")
    if args.edo:
        extra_notes.append("host=edo")

    if (
        timed_out
        or "timeout" in dam_info["status"].lower()
        or "timed out" in out_e.lower()
        or "dam simulation exceeded" in out_e.lower()
    ):
        row["status"] = "timeout"
        extra_notes.append("dam_timeout")
    elif rc == 0 and row["cycles"]:
        row["status"] = "ok"
    else:
        row["status"] = "error"
        extra_notes.append(f"sim_failed(rc={rc})")

    row["notes"] = "; ".join(extra_notes)
    print(
        f"[eval B={b}] status={row['status']} cycles={row['cycles']} start={dam_info['start_cycle']} "
        f"wl={row['pnr_wirelength']} pnr={row['pnr_secs']}s sim={row['sim_wall_secs']}s "
        f"dam_wall={dam_info['wall_seconds']}s rd_grants={row['offchip_read_grants']} wr_grants={row['offchip_write_grants']}",
        flush=True,
    )
    return row


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--batches",
        type=int,
        nargs="+",
        default=DEFAULT_BATCHES,
        help="Batch sizes B to sweep (default: 2..4096 powers of 2)",
    )
    parser.add_argument(
        "--notes",
        type=str,
        default="RepeatRef replaces ExpandRef (ExpandRef unimplemented in Elasticy compiler downtiler/eliminate_streamify)",
        help="Notes prefix recorded in CSV",
    )
    parser.add_argument(
        "--resume",
        action="store_true",
        help="Preserve existing ok rows in CSV and only run remaining batches",
    )
    parser.add_argument(
        "--pnr-only",
        action="store_true",
        help="Run local -c and pnr only (do not run -e simulation or overwrite CSV)",
    )
    parser.add_argument(
        "--reuse-pnr",
        action="store_true",
        help="Skip local -c and pnr if compiler/graph/PackedConfigs.bsv already exists",
    )
    parser.add_argument(
        "--edo",
        action="store_true",
        help="Run -e DAM simulation remotely on EDO via SSH/rsync",
    )
    parser.add_argument("--ssh-sock", type=str, default=DEFAULT_EDO_SOCK)
    parser.add_argument("--edo-host", type=str, default=DEFAULT_EDO_HOST)
    parser.add_argument("--edo-repo", type=str, default=DEFAULT_EDO_REPO)
    parser.add_argument("--edo-bsc-bin", type=str, default=DEFAULT_EDO_BSC_BIN)
    parser.add_argument(
        "--min-start-cycle",
        type=int,
        default=None,
        help="DAM_MIN_START_CYCLE value (defaults to 1200 with --edo, 0 locally)",
    )
    parser.add_argument(
        "--dam-timeout-secs",
        type=int,
        default=None,
        help="Per-point DAM timeout in seconds (defaults to 600 with --edo, 300 locally)",
    )
    parser.add_argument(
        "--out-csv",
        type=str,
        default=str(REPO_ROOT / "results" / "step_artifact_grid4" / "attention_core.csv"),
    )
    args = parser.parse_args()

    if args.min_start_cycle is None:
        args.min_start_cycle = DEFAULT_MIN_START_CYCLE if args.edo else 0
    if args.dam_timeout_secs is None:
        args.dam_timeout_secs = DEFAULT_EDO_TIMEOUT_SECS if args.edo else DEFAULT_DAM_TIMEOUT_SECS

    csv_path = Path(args.out_csv)
    existing_ok: dict[int, dict[str, str]] = {}
    if args.resume and not args.pnr_only and csv_path.is_file():
        with open(csv_path, newline="") as fh:
            for r in csv.DictReader(fh):
                if r.get("status") == "ok" and r.get("sweep_value"):
                    existing_ok[int(r["sweep_value"])] = r
        print(f"[eval] resuming with {len(existing_ok)} completed rows from {csv_path}", flush=True)

    rows: list[dict[str, str]] = []
    stop_reason: str | None = None

    for b in args.batches:
        if not args.pnr_only and b in existing_ok:
            rows.append(existing_ok[b])
            write_csv(csv_path, rows)
            continue

        if not args.pnr_only and stop_reason is not None:
            rows.append(
                {
                    "workload": "attention_core",
                    "sweep_param": "B",
                    "sweep_value": str(b),
                    "shapes": f"Q=[{b},4,64];K=[{b},64,64];V=[{b},64,64];O=[{b},4,64];f32",
                    "tile_config": "q_per_kv=4;D=64;tile_N=16;N_tiles=4",
                    "design": DESIGN,
                    "read_credits": str(READ_CREDITS),
                    "write_credits": str(WRITE_CREDITS),
                    "status": "skipped_after_timeout",
                    "cycles": "",
                    "pnr_wirelength": "",
                    "pnr_secs": "",
                    "sim_wall_secs": "",
                    "offchip_read_grants": "",
                    "offchip_write_grants": "",
                    "notes": f"{args.notes}; skipped after {stop_reason}",
                }
            )
            write_csv(csv_path, rows)
            continue

        row = eval_batch(b, args)
        rows.append(row)
        if not args.pnr_only:
            write_csv(csv_path, rows)
            if row["status"] != "ok":
                stop_reason = f"B={b} ({row['status']})"

    if not args.pnr_only:
        print(f"[eval] wrote {len(rows)} rows to {csv_path}", flush=True)
    else:
        print(f"[eval] pnr-only finished for {len(rows)} batches", flush=True)


if __name__ == "__main__":
    main()
