#!/usr/bin/env python3
"""CI runner for the Qwen MoE example on Lagos.

Runs one of three simulation modes with a 10-hour timeout and reports the
measured cycle count to stdout, a JSON file, and $GITHUB_STEP_SUMMARY:
  - rust-dfsim     : Rust software dataflow simulator (-c -d --dfsim-backend software)
  - bluesim-ooc    : Unplaced Bluesim DAM operators (--scalar-bits 1 --tensor-io mock)
  - placed-dam-n4  : Placed grid_n=4 single-chip 4-DAM-context Elasticy (monolithic-n4-2x2)
"""
from __future__ import annotations

import argparse
from collections import deque
from contextlib import contextmanager
import fcntl
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
TEN_HOURS_SECS = 10 * 3600


def ensure_step_tl_protos() -> None:
    proto_out = REPO_ROOT / "step_tl" / "src" / "proto"
    proto_dir = REPO_ROOT / "step_tl" / "step_perf_ir" / "proto"
    proto_out.mkdir(parents=True, exist_ok=True)
    # Prefer grpc_tools.protoc (modern libprotoc matching Python protobuf runtime)
    # over an older system protoc (e.g. Ubuntu 22.04's 3.12).
    has_grpc_protoc = (
        subprocess.run(
            [sys.executable, "-c", "import grpc_tools.protoc"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        ).returncode
        == 0
    )
    if has_grpc_protoc:
        cmd = [
            sys.executable,
            "-m",
            "grpc_tools.protoc",
            "-I.",
            f"--python_out={proto_out}",
            "graph.proto",
            "ops.proto",
            "datatype.proto",
            "func.proto",
        ]
    else:
        cmd = [
            "protoc",
            "--experimental_allow_proto3_optional",
            f"--python_out={proto_out}",
            "graph.proto",
            "ops.proto",
            "datatype.proto",
            "func.proto",
        ]
    subprocess.run(cmd, cwd=proto_dir, check=True)


@contextmanager
def symbolica_lock():
    """Serialize pnr invocations across parallel runners on the same host (Symbolica single-instance limit)."""
    lock_dir = Path(os.environ.get("TMPDIR", "/tmp"))
    lock_dir.mkdir(parents=True, exist_ok=True)
    lock_path = lock_dir / "symbolica-pnr.lock"
    with open(lock_path, "w") as fh:
        print(f"[ci] waiting for Symbolica lock: {lock_path}", flush=True)
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        print(f"[ci] acquired Symbolica lock: {lock_path}", flush=True)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
            print(f"[ci] released Symbolica lock: {lock_path}", flush=True)


def run_cmd(cmd: list[str], *, env: dict[str, str], timeout: int, cwd: Path = REPO_ROOT) -> tuple[int, str]:
    print(f"+ {' '.join(cmd)}", flush=True)
    proc = subprocess.Popen(
        cmd,
        cwd=cwd,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
    )
    lines: deque[str] = deque(maxlen=4000)
    assert proc.stdout is not None
    start = time.monotonic()
    try:
        for line in proc.stdout:
            sys.stdout.write(line)
            sys.stdout.flush()
            lines.append(line)
            if time.monotonic() - start > timeout:
                proc.kill()
                raise subprocess.TimeoutExpired(cmd, timeout)
        rc = proc.wait(timeout=max(1, int(timeout - (time.monotonic() - start))))
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()
        raise
    return rc, "".join(lines)


def write_summary(mode: str, program: str, status: str, cycles: int | None, wall_secs: float, result_json: Path | None) -> None:
    payload = {
        "mode": mode,
        "program": program,
        "status": status,
        "cycles": cycles,
        "wall_secs": round(wall_secs, 2),
    }
    if result_json is not None:
        result_json.parent.mkdir(parents=True, exist_ok=True)
        result_json.write_text(json.dumps(payload, indent=2) + "\n")
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        cycles_str = f"`{cycles:,}`" if cycles is not None else "`n/a`"
        icon = "✅" if status == "pass" else "❌"
        with open(summary_path, "a", encoding="utf-8") as f:
            f.write(f"### {icon} {mode} (`{program}`)\n\n")
            f.write("| Mode | Program | Status | Cycles | Wall Time |\n")
            f.write("|---|---|---|---:|---:|\n")
            f.write(f"| `{mode}` | `{program}` | {status} | {cycles_str} | {wall_secs:.1f}s |\n\n")
    print(f"CI_RESULT {json.dumps(payload)}", flush=True)


def run_rust_dfsim(program: str, out_dir: Path, timeout: int, env: dict[str, str]) -> int:
    rc, _ = run_cmd(
        [
            sys.executable,
            str(REPO_ROOT / "scripts" / "run_flow.py"),
            program,
            "-c",
            "--out-dir",
            str(out_dir),
        ],
        env=env,
        timeout=timeout,
    )
    if rc != 0:
        raise RuntimeError(f"rust-dfsim compile (-c) failed with exit code {rc}")

    # Give parallel bluesim-ooc / placed-dam-n4 jobs a short head-start so their
    # ~10s pnr stages finish and release Symbolica before rust-dfsim holds it.
    print("[ci] waiting 30s so parallel Bluesim jobs finish short pnr stages first...", flush=True)
    time.sleep(30)

    cmd = [
        sys.executable,
        str(REPO_ROOT / "scripts" / "run_flow.py"),
        program,
        "-d",
        "--dfsim-backend",
        "software",
        "--dfsim-real-hex",
        "--dfsim-timeout-secs",
        str(timeout),
        "--out-dir",
        str(out_dir),
    ]
    with symbolica_lock():
        rc, output = run_cmd(cmd, env=env, timeout=timeout)
    if rc != 0:
        raise RuntimeError(f"rust-dfsim failed with exit code {rc}")
    m = re.search(r"DF sim: elapsed cycles = Some\((\d+)\)", output)
    if not m:
        raise RuntimeError("rust-dfsim completed but cycle count was not found in output")
    return int(m.group(1))


def run_bluesim_ooc(program: str, out_dir: Path, timeout: int, threads: int, env: dict[str, str]) -> int:
    # 1. Compile STeP -> .pb + .npy sidecars
    rc, _ = run_cmd(
        [
            sys.executable,
            str(REPO_ROOT / "scripts" / "run_flow.py"),
            program,
            "-c",
            "--out-dir",
            str(out_dir),
        ],
        env=env,
        timeout=timeout,
    )
    if rc != 0:
        raise RuntimeError(f"compile (-c) failed with exit code {rc}")

    # 2. Build pnr binary and export operator-dfsim/graph.json + OperatorConfigs.bsv
    rc, _ = run_cmd(
        ["cargo", "build", "--release", "--bin", "pnr", "-p", "compiler"],
        cwd=REPO_ROOT / "compiler",
        env=env,
        timeout=timeout,
    )
    if rc != 0:
        raise RuntimeError(f"cargo build pnr failed with exit code {rc}")

    target_dir = Path(env.get("CARGO_TARGET_DIR", str(REPO_ROOT / "compiler" / "target")))
    pnr_bin = target_dir / "release" / "pnr"
    step_dir = out_dir / "step"
    compiler_out = out_dir / "compiler"
    ooc_dir = compiler_out / "operator-dfsim"
    ooc_dir.mkdir(parents=True, exist_ok=True)
    pb_path = step_dir / f"{program}.pb"

    export_env = env.copy()
    export_env["HWSIM_DFSIM_BACKEND"] = "bluesim"
    export_env["HWSIM_OPERATOR_DIR"] = str(ooc_dir)
    export_env["HWSIM_OPERATOR_EXPORT_ONLY"] = "1"
    with symbolica_lock():
        rc, _ = run_cmd(
            [str(pnr_bin), "--pb", str(pb_path), "--out-dir", str(compiler_out), "--dfsim-only"],
            env=export_env,
            timeout=timeout,
        )
    if rc != 0:
        raise RuntimeError(f"pnr operator export failed with exit code {rc}")
    graph_json = ooc_dir / "graph.json"
    if not graph_json.is_file():
        raise RuntimeError(f"pnr did not emit {graph_json}")

    # 3. Run independent unplaced Bluesim DAM operators (--scalar-bits 1 --tensor-io mock)
    before = set((ooc_dir / "runs").glob("*")) if (ooc_dir / "runs").is_dir() else set()
    rc, _ = run_cmd(
        [
            sys.executable,
            str(REPO_ROOT / "hardware" / "sim" / "operators" / "run.py"),
            str(graph_json),
            "--data-dir",
            str(step_dir),
            "--scalar-bits",
            "1",
            "--tensor-io",
            "mock",
            "--trace",
            "off",
            "--threads",
            str(threads),
            "--max-cycles",
            "5000000",
            "--timeout-secs",
            str(timeout),
        ],
        env=env,
        timeout=timeout,
    )
    if rc != 0:
        raise RuntimeError(f"bluesim-ooc run.py failed with exit code {rc}")

    after = sorted(
        (p for p in (ooc_dir / "runs").glob("*") if p not in before),
        key=lambda p: p.stat().st_mtime,
    )
    if not after:
        raise RuntimeError(f"no run directory found under {ooc_dir / 'runs'}")
    result_path = after[-1] / "result.json"
    res = json.loads(result_path.read_text())
    if res.get("status") != "complete":
        raise RuntimeError(f"bluesim-ooc did not complete: {res}")
    return int(res["cycles"])


def run_placed_dam_n4(program: str, out_dir: Path, timeout: int, env: dict[str, str]) -> int:
    design = str(REPO_ROOT / "designs" / "monolithic-n4-2x2.json")
    rc, _ = run_cmd(
        [
            sys.executable,
            str(REPO_ROOT / "scripts" / "run_flow.py"),
            program,
            "-c",
            "--design",
            design,
            "--out-dir",
            str(out_dir),
        ],
        env=env,
        timeout=timeout,
    )
    if rc != 0:
        raise RuntimeError(f"placed-dam-n4 compile (-c) failed with exit code {rc}")

    with symbolica_lock():
        rc, _ = run_cmd(
            [
                sys.executable,
                str(REPO_ROOT / "scripts" / "run_flow.py"),
                program,
                "-p",
                "--design",
                design,
                "--out-dir",
                str(out_dir),
            ],
            env=env,
            timeout=timeout,
        )
    if rc != 0:
        raise RuntimeError(f"placed-dam-n4 place-and-route (-p) failed with exit code {rc}")

    # Stage real metadata/selector .npy inputs as <id>.hex in step/ (data_dir)
    # and mock bulk tensor reads/writes, matching bluesim-ooc --tensor-io mock.
    import numpy as np
    step_dir = out_dir / "step"
    for src in sorted(step_dir.glob("*.npy")):
        stem = src.stem
        if stem.startswith("MetadataGen_"):
            fid = stem.split("_", 1)[1]
            data = np.load(src, allow_pickle=False)
            values = (f"{int(v) & 0xffffffff:08x}" for v in data.ravel())
            (step_dir / f"{fid}.hex").write_text("\n".join(values) + "\n")
        elif stem.startswith("SelectGen_"):
            fid = stem.split("_", 1)[1]
            data = np.load(src, allow_pickle=False)
            values = (
                f"{sum((1 << i) for i, b in enumerate(row) if b):032x}"
                for row in data.reshape(-1, data.shape[-1])
            )
            (step_dir / f"{fid}.hex").write_text("\n".join(values) + "\n")

    dam_env = dict(env, DAM_MOCK_TENSOR_READS="1", DAM_MOCK_TENSOR_WRITES="1")
    cmd = [
        sys.executable,
        str(REPO_ROOT / "scripts" / "run_flow.py"),
        program,
        "-e",
        "--design",
        design,
        "--elasticy-backend",
        "dam",
        "--dam-scalar-bits",
        "1",
        "--dam-max-cycles",
        "5000000",
        "--dam-timeout-secs",
        str(timeout),
        "--out-dir",
        str(out_dir),
    ]
    rc, output = run_cmd(cmd, env=dam_env, timeout=timeout)
    if rc != 0:
        raise RuntimeError(f"placed-dam-n4 elasticy (-e) failed with exit code {rc}")

    # Check DAM result.json first, fall back to stdout cycle regex
    for cand in sorted(out_dir.rglob("result.json"), key=lambda p: p.stat().st_mtime, reverse=True):
        try:
            data = json.loads(cand.read_text())
        except Exception:
            continue
        if isinstance(data, dict) and "cycles" in data and data.get("status") in ("complete", "ok", None):
            return int(data["cycles"])
    for pat in (
        r'"cycles"\s*:\s*(\d+)',
        r"total[_\s]+cycles\s*[=:]\s*(\d+)",
        r"(?:elapsed|execution)\s+cycles\s*[=:]\s*(\d+)",
    ):
        m = re.search(pat, output, re.IGNORECASE)
        if m:
            return int(m.group(1))
    raise RuntimeError("placed-dam-n4 completed but cycle count was not found")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", required=True, choices=("rust-dfsim", "bluesim-ooc", "placed-dam-n4"))
    parser.add_argument("--program", default="dynamic_combined_elasticy_qwen_real")
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--result-json", type=Path, default=None)
    parser.add_argument("--timeout-secs", type=int, default=TEN_HOURS_SECS)
    parser.add_argument("--threads", type=int, default=16)
    args = parser.parse_args()

    ensure_step_tl_protos()
    args.out_dir.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env.setdefault("PYO3_USE_ABI3_FORWARD_COMPATIBILITY", "1")

    t0 = time.monotonic()
    try:
        if args.mode == "rust-dfsim":
            cycles = run_rust_dfsim(args.program, args.out_dir, args.timeout_secs, env)
        elif args.mode == "bluesim-ooc":
            cycles = run_bluesim_ooc(args.program, args.out_dir, args.timeout_secs, args.threads, env)
        else:
            cycles = run_placed_dam_n4(args.program, args.out_dir, args.timeout_secs, env)
        write_summary(args.mode, args.program, "pass", cycles, time.monotonic() - t0, args.result_json)
    except Exception as exc:
        write_summary(args.mode, args.program, "fail", None, time.monotonic() - t0, args.result_json)
        print(f"ERROR: {exc}", file=sys.stderr, flush=True)
        sys.exit(1)


if __name__ == "__main__":
    main()
