"""Directory layout for `example/out/<program>/` used by run_flow and related scripts."""

from __future__ import annotations

from pathlib import Path

STEP = "step"
STEP_GRAPH = "graph"
ANALYSIS = "analysis"
COMPILER = "compiler"
FPGA = "fpga"


def step_dir(program_out: Path) -> Path:
    """STeP compile/sim artifacts: .pb, .npy, config, golden, traces, graph viz, dfsim hex plan."""
    return program_out / STEP


def step_graph_dir(program_out: Path) -> Path:
    """Timestamped .svg / .dot graph dumps from save_graph_format."""
    return step_dir(program_out) / STEP_GRAPH


def analysis_dir(program_out: Path) -> Path:
    """Cross-sim analysis reports."""
    return program_out / ANALYSIS


def compiler_dir(program_out: Path) -> Path:
    """compiler PnR / dfsim outputs."""
    return program_out / COMPILER


def fpga_dir(program_out: Path) -> Path:
    """FPGA-collect artifacts: the program's AXI-Lite replay trace (trace.txt)."""
    return program_out / FPGA
