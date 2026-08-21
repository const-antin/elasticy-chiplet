"""
Smaller Mixtral MoE with configuration time-multiplexing (1 region).

- Static tiling: ``test_static_tile_timeshare_moe`` (revet / fixed tile_N)
- Dynamic tiling: ``test_dynamic_tile_timeshare_moe`` (dyn_tile / round_N)

Moved from ``step_tl/tests/test_elasticy_timeshare_mixtral.py`` for elasticy-integrated.

Run from repo root::

  pytest tests/test_smaller_mixtral_timeshare.py -s
  pytest tests/test_smaller_mixtral_timeshare.py -s --mixtral-hw-serialize
"""

from __future__ import annotations

import pytest
import torch

from tests._mixtral_timeshare_common import SmallerMixtral, make_mixtral_inputs
from tests.conftest import mixtral_simulate_rust

from timeshare_mem_bound.test_membound_qwen_sweep_dyn_tile import (
    run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile,
)
from timeshare_mem_bound.test_membound_qwen_sweep_revet import (
    run_timeshare_mn_mk_gemm_reshape_fixed_fanout_revet,
)


@pytest.fixture
def mixtral_cwd(tmp_path, monkeypatch):
    """Graph export writes into the process cwd (same as legacy step_tl tests)."""
    monkeypatch.chdir(tmp_path)
    return tmp_path


@pytest.fixture
def mixtral_inputs():
    return make_mixtral_inputs(seed=5)


def test_static_tile_timeshare_moe(mixtral_cwd, mixtral_inputs, request):
    """Static tile sizes (tile_N × tile_F) + timeshare / config time-multiplexing."""
    model_config, input_tensor, expert_indices = mixtral_inputs
    simulate_rust = mixtral_simulate_rust(request)

    (
        off_chip_traffic,
        on_chip_requirement,
        cycles,
        duration_s,
        per_expert_accum_unit_on_chip,
        expert_region_unit_on_chip,
        _allocated_comp_flops,
    ) = run_timeshare_mn_mk_gemm_reshape_fixed_fanout_revet(
        tile_N=32,
        tile_F=64,
        input_tensor=input_tensor,
        expert_indices=expert_indices,
        model_config=model_config,
        simulate_rust=simulate_rust,
        gold_check=False,
        save_graph=False,
        n_par_region=1,
        flops=1024,
        flops_for_weighted_sum=1024,
        par_dispatch=4,
        mock_bf16=False,
    )

    assert expert_indices.shape[1] == model_config.n_activated_experts
    if simulate_rust == "serialize":
        assert (mixtral_cwd / "graph.pb").is_file()
    elif simulate_rust == "hw_serialize":
        assert (mixtral_cwd / "graph_32.pb").is_file() or any(
            mixtral_cwd.glob("graph_*.pb")
        )


def test_dynamic_tile_timeshare_moe(mixtral_cwd, mixtral_inputs, request):
    """Dynamic tiling (round_N) + timeshare / config time-multiplexing."""
    model_config, input_tensor, expert_indices = mixtral_inputs
    simulate_rust = mixtral_simulate_rust(request)

    (
        off_chip_traffic,
        on_chip_requirement,
        cycles,
        duration_s,
        per_expert_accum_unit_on_chip,
        expert_region_unit_on_chip,
        _allocated_comp_flops,
    ) = run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile(
        round_N=16,
        tile_F=64,
        input_tensor=input_tensor,
        expert_indices=expert_indices,
        model_config=model_config,
        simulate_rust=simulate_rust,
        gold_check=False,
        save_graph=False,
        n_par_region=1,
        flops=1024,
        flops_for_weighted_sum=1024,
        par_dispatch=4,
        mock_bf16=False,
    )

    assert expert_indices.shape[1] == model_config.n_activated_experts
    if simulate_rust == "serialize":
        assert (mixtral_cwd / "graph.pb").is_file()
    elif simulate_rust == "hw_serialize":
        assert (mixtral_cwd / "graph_dyn_tile.pb").is_file()


@pytest.mark.hw_serialize
def test_static_tile_hw_serialize_export(mixtral_cwd, mixtral_inputs):
    """Full smallermixtral_timemultiplex static export (graph_32.pb + hex)."""
    model_config, input_tensor, expert_indices = mixtral_inputs
    run_timeshare_mn_mk_gemm_reshape_fixed_fanout_revet(
        tile_N=32,
        tile_F=64,
        input_tensor=input_tensor,
        expert_indices=expert_indices,
        model_config=model_config,
        simulate_rust="hw_serialize",
        gold_check=False,
        save_graph=True,
        n_par_region=1,
        flops=1024,
        flops_for_weighted_sum=1024,
        par_dispatch=4,
        mock_bf16=False,
    )
    assert (mixtral_cwd / "graph_32.pb").is_file()


@pytest.mark.hw_serialize
def test_dynamic_tile_hw_serialize_export(mixtral_cwd, mixtral_inputs):
    """Full smallermixtral_timemultiplex_dyn_tile export (graph_dyn_tile.pb + hex)."""
    model_config, input_tensor, expert_indices = mixtral_inputs
    run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile(
        round_N=16,
        tile_F=64,
        input_tensor=input_tensor,
        expert_indices=expert_indices,
        model_config=model_config,
        simulate_rust="hw_serialize",
        gold_check=False,
        save_graph=True,
        n_par_region=1,
        flops=1024,
        flops_for_weighted_sum=1024,
        par_dispatch=4,
        mock_bf16=False,
    )
    assert (mixtral_cwd / "graph_dyn_tile.pb").is_file()
