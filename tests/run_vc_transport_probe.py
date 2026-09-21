#!/usr/bin/env python3
"""Build and run strict VC-router and interconnect transport probes.

The router probe proves cycle-by-cycle transport separately from the
credit-window probe.  Use --build-dir to retain compiler logs, schedules,
generated simulator sources, binaries, and run logs.
"""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


FORBIDDEN_OUTPUT = re.compile(r"\b(?:FAIL|FATAL|TIMEOUT)\b|payload mismatch", re.IGNORECASE)


def _run_command(command, *, cwd, env):
    return subprocess.run(
        command,
        cwd=cwd,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )


def _build_and_run(*, common, source, top, name, verdicts, out, env):
    build = out / name
    build.mkdir(parents=True, exist_ok=True)
    binary = build / "probe"
    compile_log = []

    compile_steps = (
        ["-u", "-g", top, "-show-schedule", "-sched-dot", str(source)],
        ["-e", top, "-o", str(binary)],
    )
    for arguments in compile_steps:
        command = common(build) + arguments
        result = _run_command(command, cwd=build, env=env)
        compile_log.append("$ " + " ".join(command) + "\n" + result.stdout)
        (build / "compile.log").write_text("\n".join(compile_log))
        if result.returncode:
            raise SystemExit(
                f"{name}: bsc exited {result.returncode}\n{result.stdout[-8000:]}"
            )

    result = _run_command([str(binary)], cwd=build, env=env)
    (build / "run.log").write_text(result.stdout)
    if result.returncode:
        raise SystemExit(
            f"{name}: simulator exited {result.returncode}\n{result.stdout[-8000:]}"
        )
    forbidden = FORBIDDEN_OUTPUT.search(result.stdout)
    if forbidden:
        raise SystemExit(
            f"{name}: rejected runtime marker {forbidden.group(0)!r}\n"
            f"{result.stdout[-8000:]}"
        )
    missing = [verdict for verdict in verdicts if verdict not in result.stdout]
    if missing:
        raise SystemExit(
            f"{name}: missing verdict(s): {', '.join(missing)}\n"
            f"{result.stdout[-8000:]}"
        )
    summary = [
        line
        for line in result.stdout.splitlines()
        if line.startswith(("PASS ", "MEASURE "))
    ]
    print("\n".join(summary))


def run(out, bsc_contrib=None):
    root = Path(__file__).resolve().parents[1]
    hardware = root / "elasticy"
    bsc = os.environ.get("BSC") or shutil.which("bsc")
    if not bsc:
        raise SystemExit("bsc is required for this hardware regression")

    out.mkdir(parents=True, exist_ok=True)
    paths = {
        str(source.parent)
        for tree in ("src", "res", "bsc-contrib/Libraries")
        for source in (hardware / tree).rglob("*.bsv")
    }
    if bsc_contrib is not None:
        if not bsc_contrib.is_dir():
            raise SystemExit(f"bsc-contrib library directory not found: {bsc_contrib}")
        paths.add(str(bsc_contrib))
    paths = sorted(paths)
    env = dict(os.environ, LC_ALL="C")

    def common(build):
        return [
            bsc,
            "-sim",
            "-aggressive-conditions",
            "-cpp",
            "-Xcpp",
            "-Wno-invalid-pp-token",
            "-D",
            "CHIPLET_SYSTEM",
            "-D",
            "CHIPLET_GRID_N=2",
            "-D",
            "SIM_SCALAR_BITS=4",
            "-bdir",
            str(build),
            "-simdir",
            str(build),
            "-info-dir",
            str(build),
            "-p",
            ":".join(["+", *paths]),
        ]

    _build_and_run(
        common=common,
        source=root / "tests/fixtures/vc_transport/VCTransportProbe.bsv",
        top="mkVCTransportProbe",
        name="router",
        verdicts=(
            "PASS router directional continuous",
            "PASS router local continuous",
            "PASS vc router transport",
        ),
        out=out,
        env=env,
    )
    _build_and_run(
        common=common,
        source=hardware / "test/Interconnect/VCInterconnectThroughputTest.bsv",
        top="mkVCInterconnectThroughputTest",
        name="credit-window",
        verdicts=("PASS non-corner credit window",),
        out=out,
        env=env,
    )
    print("PASS vc transport baseline")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--build-dir",
        type=Path,
        help="retain compiler logs, schedules, simulator products, and run logs",
    )
    parser.add_argument(
        "--bsc-contrib",
        type=Path,
        help="read-only bsc-contrib/Libraries fallback for sparse worktrees",
    )
    args = parser.parse_args()
    bsc_contrib = args.bsc_contrib.resolve() if args.bsc_contrib else None
    if args.build_dir:
        run(args.build_dir.resolve(), bsc_contrib)
    else:
        with tempfile.TemporaryDirectory(prefix="vc-transport-probe-") as directory:
            run(Path(directory), bsc_contrib)
