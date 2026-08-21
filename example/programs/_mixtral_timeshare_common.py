"""Build smaller Mixtral MoE graphs (config time-multiplexing, 1 region)."""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from timeshare_mem_bound.test_membound_qwen_sweep_dyn_tile import (
    timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile,
)
from timeshare_mem_bound.test_membound_qwen_sweep_revet import (
    timeshare_mn_mk_gemm_reshape_fixed_fanout_revet,
)
from utils.moe import topk_to_multihot, topk_to_onehot

# Matches tests/test_smaller_mixtral_timeshare.py and legacy step_tl harness.
PAR_DISPATCH = 4
N_PAR_REGION = 1
UNIT_FLOPS = 1024
FLOPS_WEIGHTED_SUM = 1024
TILE_F = 64
TILE_N_STATIC = 32
ROUND_N_DYNAMIC = 16


@dataclass
class SmallerMixtral:
    n_routed_experts: int = 8
    n_activated_experts: int = 2
    dim: int = 512
    moe_inter_dim: int = 1792


def _repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def _expert_routing_stem(*, iter_idx: int, layer: int) -> str:
    return f"iter_{iter_idx:03d}_layer_{layer:03d}"


def _expert_routing_candidates(
    *,
    iter_idx: int = 8,
    layer: int = 10,
) -> list[Path]:
    """Search paths for ``iter_XXX_layer_YYY.npz`` (Mixtral routing traces in-repo)."""
    env = os.environ.get("EXPERT_ROUTING_NPZ")
    if env:
        return [Path(env).expanduser().resolve()]

    root = _repo_root()
    stem = _expert_routing_stem(iter_idx=iter_idx, layer=layer)
    compact = f"iter{iter_idx:03d}_layer{layer:03d}"

    candidates: list[Path] = [
        root / "tests" / "fixtures" / f"expert_indices_{compact}.npz",
        root / "step_tl" / "dyn_tiling" / "expert_routing" / "mixtral_b64" / f"{stem}.npz",
        root
        / "step_tl"
        / "expert_routing_data"
        / "processed_mixtral"
        / "expr_per_layer"
        / f"{stem}.npz",
        root
        / "expert_routing_data"
        / "processed_mixtral"
        / "expr_per_layer"
        / f"{stem}.npz",
    ]
    if iter_idx == 8 and layer == 10:
        candidates.append(root / "elasticy" / "expert_selection_mixtral.npz")

    routing_root = root / "step_tl" / "dyn_tiling" / "expert_routing"
    if routing_root.is_dir():
        for sub in sorted(routing_root.iterdir()):
            if not sub.is_dir() or not sub.name.startswith("mixtral"):
                continue
            p = sub / f"{stem}.npz"
            if p not in candidates:
                candidates.append(p)

    return candidates


def resolve_expert_routing_npz(
    *,
    iter_idx: int = 8,
    layer: int = 10,
) -> Path | None:
    for path in _expert_routing_candidates(iter_idx=iter_idx, layer=layer):
        if path.is_file():
            return path
    return None


def load_expert_indices(
    *,
    iter_idx: int = 8,
    layer: int = 10,
    seed: int = 5,
    batch: int = 32,
    model_config: SmallerMixtral | None = None,
) -> torch.Tensor:
    model_config = model_config or SmallerMixtral()
    path = resolve_expert_routing_npz(iter_idx=iter_idx, layer=layer)
    if path is not None:
        return torch.from_numpy(np.load(path)["data"])

    gen = torch.Generator().manual_seed(seed + iter_idx * 1000 + layer)
    return torch.stack(
        [
            torch.randint(0, model_config.n_routed_experts, (batch,), generator=gen),
            torch.randint(0, model_config.n_routed_experts, (batch,), generator=gen),
        ],
        dim=1,
    )


def make_mixtral_inputs(
    *,
    seed: int = 5,
    iter_idx: int = 8,
    layer: int = 10,
    model_config: SmallerMixtral | None = None,
) -> tuple[SmallerMixtral, torch.Tensor, torch.Tensor]:
    """Same fixture as pytest: expert_indices + one RNG draw (discarded by run_timeshare)."""
    model_config = model_config or SmallerMixtral()
    expert_indices = load_expert_indices(
        iter_idx=iter_idx, layer=layer, seed=seed, model_config=model_config
    )
    torch.manual_seed(seed)
    input_tensor = torch.randn(expert_indices.shape[0], model_config.dim)
    return model_config, input_tensor, expert_indices


def _concat_weights_per_region(
    w_list: list[torch.Tensor],
    *,
    model_config: SmallerMixtral,
    n_par_region: int,
) -> list[torch.Tensor]:
    expert_per_region = model_config.n_routed_experts // n_par_region
    return [
        torch.cat(
            w_list[i * expert_per_region : (i + 1) * expert_per_region],
            dim=0,
        )
        for i in range(n_par_region)
    ]


def _prep_timeshare_tensors(
    model_config: SmallerMixtral,
    expert_indices: torch.Tensor,
    *,
    n_par_region: int = N_PAR_REGION,
) -> dict[str, Any]:
    """
    Tensor prep matching ``run_timeshare_mn_mk_gemm_reshape_fixed_fanout_*``
    after ``make_mixtral_inputs`` (pytest order).
    """
    batch = expert_indices.shape[0]

    input_tensor = torch.randn(batch, model_config.dim)

    expert_multihot = topk_to_multihot(expert_indices, model_config.n_routed_experts)
    expert_onehot = topk_to_onehot(expert_indices, model_config.n_routed_experts)
    expert_weights = torch.softmax(
        torch.randn(batch, model_config.n_activated_experts), dim=-1
    )

    linear_gate_list = [
        torch.nn.Linear(model_config.dim, model_config.moe_inter_dim, bias=False)
        for _ in range(model_config.n_routed_experts)
    ]
    linear_up_list = [
        torch.nn.Linear(model_config.dim, model_config.moe_inter_dim, bias=False)
        for _ in range(model_config.n_routed_experts)
    ]
    linear_down_list = [
        torch.nn.Linear(model_config.moe_inter_dim, model_config.dim, bias=False)
        for _ in range(model_config.n_routed_experts)
    ]

    w_gate = [
        lg.weight.T.detach().clone().contiguous() for lg in linear_gate_list
    ]
    w_up = [lu.weight.T.detach().clone().contiguous() for lu in linear_up_list]
    w_down = [
        ld.weight.T.detach().clone().contiguous() for ld in linear_down_list
    ]

    return {
        "batch": batch,
        "input_tensor": input_tensor,
        "expert_multihot": expert_multihot,
        "expert_onehot": expert_onehot,
        "expert_weights": expert_weights,
        "w_gate_list": _concat_weights_per_region(
            w_gate, model_config=model_config, n_par_region=n_par_region
        ),
        "w_up_list": _concat_weights_per_region(
            w_up, model_config=model_config, n_par_region=n_par_region
        ),
        "w_down_list": _concat_weights_per_region(
            w_down, model_config=model_config, n_par_region=n_par_region
        ),
    }


def build_mixtral_timeshare_graph(
    seed: int = 5,
    *,
    dynamic: bool,
) -> MultiDiGraph:
    """
    Smaller Mixtral MoE with configuration time-multiplexing (n_par_region=1).

    dynamic=False: static tiles (tile_N × tile_F).
    dynamic=True: dynamic tiling (round_N, tile_F).
    """
    model_config, _, expert_indices = make_mixtral_inputs(seed=seed)
    tensors = _prep_timeshare_tensors(model_config, expert_indices)

    step_graph = MultiDiGraph()
    common = dict(
        step_graph=step_graph,
        model_config=model_config,
        gate_compute_bw=UNIT_FLOPS,
        up_compute_bw=UNIT_FLOPS,
        act_fn_compute_bw=UNIT_FLOPS,
        mult_compute_bw=UNIT_FLOPS,
        down_compute_bw=UNIT_FLOPS,
        weight_scale_compute_bw=FLOPS_WEIGHTED_SUM,
        accum_compute_bw=FLOPS_WEIGHTED_SUM,
        n_par_region=N_PAR_REGION,
        mock_bf16=False,
        par_dispatch=PAR_DISPATCH,
        **tensors,
    )

    if dynamic:
        timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile(
            round_N=ROUND_N_DYNAMIC,
            tile_F=TILE_F,
            **common,
        )
    else:
        timeshare_mn_mk_gemm_reshape_fixed_fanout_revet(
            tile_N=TILE_N_STATIC,
            tile_F=TILE_F,
            **common,
        )

    return infer_broadcast(step_graph)
