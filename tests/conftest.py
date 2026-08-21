"""Pytest setup for elasticy-integrated (STeP + step_tl MoE tests)."""

from __future__ import annotations

import os
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent
STEP_TL = REPO_ROOT / "step_tl"
STEP_SRC = STEP_TL / "src"
FIXTURES = Path(__file__).resolve().parent / "fixtures"


def _prepend_path(path: Path) -> None:
    s = str(path)
    if s not in sys.path:
        sys.path.insert(0, s)


# step_tl/src: sim, rewrite, utils, step_py
for sub in ("", "step_py", "sim", "proto"):
    _prepend_path(STEP_SRC / sub if sub else STEP_SRC)
# step_tl root: dyn_tiling/, timeshare_mem_bound/, end_to_end/, tests/ (legacy)
_prepend_path(STEP_TL)
# example/programs: MoE run_flow wrappers + shared _mixtral_timeshare_common
_prepend_path(REPO_ROOT / "example")


def pytest_addoption(parser):
    parser.addoption(
        "--mixtral-hw-serialize",
        action="store_true",
        default=False,
        help="Emit graph_*.pb + .hex via hw_serialize (slow; default is serialize → graph.pb only)",
    )


def pytest_configure(config):
    config.addinivalue_line(
        "markers",
        "hw_serialize: run MoE graph through hw_serialize (hex + pb for hwsim)",
    )


def pytest_collection_modifyitems(config, items):
    if config.getoption("--mixtral-hw-serialize"):
        return
    skip_hw = pytest.mark.skip(
        reason="pass --mixtral-hw-serialize to run hw_serialize export tests"
    )
    for item in items:
        if "hw_serialize" in item.keywords:
            item.add_marker(skip_hw)


def mixtral_simulate_rust(request) -> str:
    """Default fast path: protobuf only. Use --mixtral-hw-serialize for hwsim export."""
    if request.config.getoption("--mixtral-hw-serialize"):
        return "hw_serialize"
    return os.environ.get("MIXTRAL_SIMULATE_RUST", "serialize")
