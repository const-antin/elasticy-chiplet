"""Shared entry point for the two Qwen1.5-MoE inner-layer schedules."""
import os
from pathlib import Path

from end_to_end.dynamic_combined_elasticy import run_dynamic_layer
from end_to_end.qwen_weights import load_layer_weights, tiny_layer_weights


def build_inner_layer(*, seed=42, online_softmax=False, is_tiny=None,
                      checkpoint_dir=None, layer_index=None, moe_tensor_parallel=None):
    if os.environ.get("ELASTICY_LMASK") == "1":
        raise ValueError("Qwen inner layers already mask padding; unset ELASTICY_LMASK to avoid double correction")
    chunks = int(os.environ.get("ELASTICY_FLASH_DECODE_CHUNKS", "1"))
    if chunks < 1:
        raise ValueError("Flash-decode chunks must be positive")
    if chunks > 1 and os.environ.get("ELASTICY_FLASH_DECODE_SIMPLE_MERGE") == "1":
        raise ValueError("Qwen attention must not use the unweighted SIMPLE_MERGE diagnostic")
    # The default chunk merge retains exp(m_i) weights without a global-max
    # reduction. MAXSHIFT_MERGE=1 remains available for greater exponent range.
    # Record finite/error metrics when evaluating the faster default path.
    if moe_tensor_parallel is None:
        moe_tensor_parallel = int(os.environ.get("ELASTICY_MOE_TP", "1"))
    if moe_tensor_parallel not in (1, 2):
        raise ValueError("MoE tensor parallel factor must be 1 or 2")
    if is_tiny is None:
        flag = os.environ.get("ELASTICY_IS_TINY", "1")
        if flag not in ("0", "1"):
            raise ValueError("ELASTICY_IS_TINY must be 0 or 1")
        is_tiny = flag == "1"
    layer_index = int(os.environ.get("QWEN_LAYER_INDEX", "0")) if layer_index is None else layer_index
    checkpoint_dir = checkpoint_dir or os.environ.get("QWEN_CHECKPOINT_DIR")
    root = Path(__file__).resolve().parents[2]
    weights = tiny_layer_weights(seed) if is_tiny else load_layer_weights(
        checkpoint_dir=checkpoint_dir, layer_index=layer_index,
        cache_dir=os.environ.get("QWEN_LAYER_CACHE", root / "example/out/qwen-checkpoint"),
    )
    graph, _ = run_dynamic_layer(
        model_name="qwen1_5b", is_small=is_tiny, online_softmax=online_softmax,
        tile_seq_len=16, layer_weights=weights, seed=seed, run_simulation=False,
        moe_tensor_parallel=moe_tensor_parallel,
    )
    return graph
