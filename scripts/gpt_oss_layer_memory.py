#!/usr/bin/env python3
"""BS=1 decode traffic bounds, not simulated fabric or HBM counters.

One layer, cold weights, only selected experts fetched, one read per KV element
with on-chip GQA reuse, current K/V bypassed to attention while appended to HBM.
Context includes the current token. Intermediates stay on chip. No TP/EP layout
is assumed: bytes are aggregate across the whole unsharded layer.
"""
from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
from fractions import Fraction
import json
from pathlib import Path


@dataclass(frozen=True)
class Model:
    name: str
    hidden: int
    query_heads: int
    kv_heads: int
    head_dim: int
    experts: int
    selected: int
    expert_hidden: int
    shared_hidden: int = 0
    qkv_bias: bool = False
    output_bias: bool = False
    router_bias: bool = False
    expert_bias: bool = False
    qk_norm: bool = False
    sinks: bool = False
    window: int | None = None
    source: str = ""


GPT_SOURCE = "https://huggingface.co/openai/gpt-oss-120b/blob/main/config.json"
QWEN3_SOURCE = "https://huggingface.co/Qwen/Qwen3-30B-A3B/blob/main/config.json"
QWEN15_SOURCE = "https://huggingface.co/Qwen/Qwen1.5-MoE-A2.7B/blob/main/config.json"
MODELS = (
    Model("gpt_oss_120b_full", 2880, 64, 8, 64, 128, 4, 2880,
          qkv_bias=True, output_bias=True, router_bias=True, expert_bias=True,
          sinks=True, source=GPT_SOURCE),
    Model("gpt_oss_120b_window128", 2880, 64, 8, 64, 128, 4, 2880,
          qkv_bias=True, output_bias=True, router_bias=True, expert_bias=True,
          sinks=True, window=128, source=GPT_SOURCE),
    Model("qwen3_30b_a3b_published", 2048, 32, 4, 128, 128, 8, 768,
          qk_norm=True, source=QWEN3_SOURCE),
    # Repository shape only. Learned parameter inventory follows Qwen3; this
    # is not a claim that the legacy graph implements every learned parameter.
    Model("qwen3_repository_head64_shape", 2048, 32, 4, 64, 128, 8, 768,
          qk_norm=True, source="step_tl/end_to_end/model_configs.py:Qwen30B"),
    Model("qwen15_moe_a27b_published", 2048, 16, 16, 128, 60, 4, 1408,
          shared_hidden=5632, qkv_bias=True, source=QWEN15_SOURCE),
)


def analyze(model: Model, context: int, precision: str) -> dict:
    if context < 1:
        raise ValueError("context must include at least the current token")
    # BF16 is a uniform analytical storage assumption, not the exact dtype of
    # every checkpoint scalar. Accumulations may be FP32 without HBM spills.
    scalar_bytes = 4 if precision == "fp32" else 2
    # MXFP4: 32 four-bit weights + one eight-bit scale = 17 bytes/block.
    # This scenario quantizes only GPT-OSS expert matrices, not biases.
    if precision == "gpt_mxfp4" and not model.name.startswith("gpt_oss"):
        raise ValueError("MXFP4 scenario is defined only for GPT-OSS")
    expert_bytes = Fraction(17, 32) if precision == "gpt_mxfp4" else Fraction(scalar_bytes)
    d, q, kv, f = model.hidden, model.query_heads * model.head_dim, model.kv_heads * model.head_dim, model.expert_hidden
    counts = {
        "attention_matrices": d * (q + 2 * kv) + q * d,
        "router_matrix": d * model.experts,
        "selected_expert_matrices": model.selected * 3 * d * f,
        "shared_expert_matrices": 3 * d * model.shared_hidden,
        "shared_expert_gate": d if model.shared_hidden else 0,
        "rmsnorm_scales": 2 * d + (2 * model.head_dim if model.qk_norm else 0),
        "attention_sinks": model.query_heads if model.sinks else 0,
        "attention_biases": (q + 2 * kv if model.qkv_bias else 0) + (d if model.output_bias else 0),
        "router_bias": model.experts if model.router_bias else 0,
        "selected_expert_biases": model.selected * (2 * f + d) if model.expert_bias else 0,
    }
    weight_reads = {}
    for key, count in counts.items():
        size = count * (expert_bytes if key == "selected_expert_matrices" else scalar_bytes)
        assert Fraction(size).denominator == 1
        weight_reads[key] = int(size)
    attended = min(context, model.window) if model.window else context
    kv_bytes_per_token = 2 * kv * scalar_bytes
    kv_read = (attended - 1) * kv_bytes_per_token
    kv_write = kv_bytes_per_token
    activation_bytes = d * scalar_bytes
    weights = sum(weight_reads.values())
    total = weights + kv_read + kv_write + 2 * activation_bytes
    return {
        "model": asdict(model), "context_tokens_including_current": context,
        "attended_tokens_including_current": attended, "batch_size": 1,
        "precision": precision, "scalar_bytes": scalar_bytes,
        "expert_matrix_bytes_per_element": str(expert_bytes),
        "parameter_elements_read": counts, "weight_reads_bytes": weight_reads,
        "weight_reads_total_bytes": weights,
        "historical_kv_read_bytes": kv_read, "new_kv_write_bytes": kv_write,
        "input_read_bytes": activation_bytes, "output_write_bytes": activation_bytes,
        "offchip_total_bytes": total, "offchip_total_MiB": total / 2**20,
        "layer_boundary_payload_bytes": activation_bytes,
        "naive_remote_expert_dispatch_bytes": model.selected * activation_bytes,
        "naive_remote_expert_return_bytes": model.selected * activation_bytes,
        "intermediate_hbm_spill_bytes": 0,
        "notes": [
            "Cold weights; fetch only selected experts; no inter-step weight residency credit.",
            "Whole layer aggregate, not per chip; TP/EP collective traffic is excluded.",
            "Historical K/V read once with on-chip sharing across grouped query heads.",
            "Current K/V written once and forwarded on chip, avoiding a reread.",
            "No intermediate spills; rotary coefficients generated locally; no padding/protocol traffic.",
            "Expert dispatch/return are separate link-payload scenarios, not added to HBM bytes.",
        ],
    }


def report(context: int) -> dict:
    scenarios = [analyze(m, context, p) for p in ("bf16", "fp32") for m in MODELS]
    scenarios += [analyze(m, context, "gpt_mxfp4") for m in MODELS[:2]]
    return {"kind": "analytical_minimum_data_traffic", "context_tokens": context,
            "scope": "one BS=1 decode layer; excludes embedding and final vocabulary head",
            "scenarios": scenarios}


def gpt_decode_cycle_bounds(result: dict, chiplets: int, bits_per_cycle: int) -> dict:
    """Ideal aggregate HBM service time; compute/collective time is not supplied."""
    capacity = Fraction(chiplets * bits_per_cycle, 8)
    rows = {(r["model"]["name"], r["precision"]): r for r in result["scenarios"]}
    estimates = []
    for precision in ("bf16", "gpt_mxfp4", "fp32"):
        full = rows[("gpt_oss_120b_full", precision)]
        window = rows[("gpt_oss_120b_window128", precision)]
        scalar = full["scalar_bytes"]
        # Keep activations on chip across blocks: don't count the standalone
        # layer boundary stores/loads 36 times in the whole-model lower bound.
        blocks = 18 * sum(r["offchip_total_bytes"] - r["input_read_bytes"] - r["output_write_bytes"]
                          for r in (full, window))
        vocab_weight = 201088 * 2880 * scalar
        embedding_row = final_norm = 2880 * scalar
        total = blocks + vocab_weight + embedding_row + final_norm
        estimates.append(dict(precision=precision,
            full_standalone_layer_cycles=float(Fraction(full["offchip_total_bytes"], 1) / capacity),
            window_standalone_layer_cycles=float(Fraction(window["offchip_total_bytes"], 1) / capacity),
            transformer_blocks_bytes=blocks, vocabulary_weight_bytes=vocab_weight,
            token_embedding_read_bytes=embedding_row, final_norm_weight_bytes=final_norm,
            vocabulary_projection_cycles=float(Fraction(vocab_weight, 1) / capacity),
            whole_decode_token_bytes=total,
            ideal_cycles_per_decode_token=float(Fraction(total, 1) / capacity)))
    return dict(chiplets=chiplets, memory_bits_per_chiplet_per_cycle=bits_per_cycle,
                aggregate_bytes_per_cycle=float(capacity), estimates=estimates,
                assumptions=["Weights pinned in local HBM, not already in compute-side SRAM.",
                    "Perfect balance of active expert shards across all memory interfaces.",
                    "36 blocks: 18 full and 18 windowed; current context as above.",
                    "Activations stay on chip between blocks; sampling consumes logits on chip.",
                    "Excludes compute, network, synchronization, padding and contention penalties."])


def verify_step_graph(result: dict) -> None:
    """Build full-shape meta graphs and crosscheck actual external stream sizes."""
    import sys
    root = Path(__file__).resolve().parents[1]
    sys.path[:0] = [str(root / "step_tl"), str(root / "step_tl/src")]
    import torch
    from end_to_end.gpt_oss import GPTOSSConfig, build_layer, synthetic_weights
    c = GPTOSSConfig()
    x = torch.empty((1, c.hidden_size), device="meta")
    cache = torch.empty((result["context_tokens"] - 1, c.num_key_value_heads, c.head_dim), device="meta")
    weights = synthetic_weights(c)
    checks = []
    for layer, name in ((0, "gpt_oss_120b_window128"), (1, "gpt_oss_120b_full")):
        graph = build_layer(x, cache, cache, weights, (0, 1, 2, 3), c, layer_index=layer)
        traffic = graph.traffic_bytes()
        expected = next(r for r in result["scenarios"] if r["model"]["name"] == name and r["precision"] == "fp32")
        for category, key in (("weights", "weight_reads_total_bytes"),
                ("kv_read", "historical_kv_read_bytes"), ("kv_write", "new_kv_write_bytes"),
                ("activation_read", "input_read_bytes"), ("activation_write", "output_write_bytes")):
            assert traffic.get(category, 0) == expected[key], (category, traffic, expected[key])
        total = sum(traffic.values())
        # Actual graph constants/selection metadata are additional to the ideal
        # data-only model and must remain visible instead of being folded away.
        extra = total - expected["offchip_total_bytes"]
        assert extra == traffic.get("constants", 0) + traffic.get("routing_metadata", 0)
        checks.append(dict(model=name, nodes=len(graph.graph), graph_external_bytes=traffic,
                           total_graph_external_bytes=total, total_graph_external_MiB=total / 2**20,
                           additional_constants_and_metadata_bytes=extra, status="PASS"))
    result["step_fp32_meta_graph_checks"] = checks


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--context", type=int, default=2048)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--chiplets", type=int, default=64)
    parser.add_argument("--bits-per-cycle", type=int, default=4096)
    parser.add_argument("--verify-step", action="store_true")
    args = parser.parse_args()
    if args.context < 1:
        parser.error("--context must be positive")
    if args.chiplets < 1 or args.bits_per_cycle < 1:
        parser.error("chiplet count and bits per cycle must be positive")
    result = report(args.context)
    result["gpt_oss_decode_bandwidth_bound"] = gpt_decode_cycle_bounds(result, args.chiplets, args.bits_per_cycle)
    if args.verify_step:
        verify_step_graph(result)
    print(f"BS=1, context={args.context} including current token. Analytical traffic, not measured counters.")
    print(f"{'model':36} {'storage':12} {'weights MiB':>12} {'KV R+W MiB':>12} {'total MiB':>12}")
    for row in result["scenarios"]:
        kv = row["historical_kv_read_bytes"] + row["new_kv_write_bytes"]
        print(f"{row['model']['name']:36} {row['precision']:12} {row['weight_reads_total_bytes']/2**20:12.6f} {kv/2**20:12.6f} {row['offchip_total_MiB']:12.6f}")
    for r in result["gpt_oss_decode_bandwidth_bound"]["estimates"]:
        print(f"Ideal GPT-OSS whole decode token, {r['precision']}: {r['ideal_cycles_per_decode_token']:.1f} cycles")
    for check in result.get("step_fp32_meta_graph_checks", []):
        print(f"PASS STeP graph accounting {check['model']}: {check['total_graph_external_MiB']:.6f} MiB")
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
