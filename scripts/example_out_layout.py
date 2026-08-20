"""Directory layout for `example/out/<program>/` used by run_flow and related scripts."""

from __future__ import annotations

from pathlib import Path

STEP = "step"
STEP_GRAPH = "graph"
HEX = "hex"
ANALYSIS = "analysis"
HWSIM = "hwsim"
FPGA = "fpga"


def step_dir(program_out: Path) -> Path:
    """STeP compile/sim artifacts: .pb, .npy, config, golden, traces, graph viz, dfsim hex plan."""
    return program_out / STEP


def step_graph_dir(program_out: Path) -> Path:
    """Timestamped .svg / .dot graph dumps from save_graph_format."""
    return step_dir(program_out) / STEP_GRAPH


def hex_dir(program_out: Path) -> Path:
    """Tensor .hex files from npy_to_hex."""
    return program_out / HEX


def analysis_dir(program_out: Path) -> Path:
    """Cross-sim analysis reports."""
    return program_out / ANALYSIS


def hwsim_dir(program_out: Path) -> Path:
    """hwsim PnR / dfsim outputs."""
    return program_out / HWSIM


def fpga_dir(program_out: Path) -> Path:
    """FPGA-collect artifacts: the program's AXI-Lite replay trace (trace.txt)."""
    return program_out / FPGA
