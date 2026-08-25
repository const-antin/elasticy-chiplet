from abc import ABC
from dataclasses import dataclass


@dataclass
class BaseModelConfig(ABC):
    """Abstract base class for Qwen 30B model configurations."""

    # Attention configs
    hidden_dim: int
    head_dim: int
    num_heads: int
    num_kv_heads: int
    query_per_kvhead: int  # Should be (num_heads / num_kv_heads)

    # MoE configs
    n_routed_experts: int
    n_activated_experts: int
    dim: int
    moe_inter_dim: int


@dataclass
class SmallerQwen30B(BaseModelConfig):  # 16x scaled down version for each dimension
    # Attention configs
    hidden_dim: int = 2048 // 16
    head_dim: int = 64 // 4
    num_heads: int = 32 // 4
    num_kv_heads: int = 4 // 2
    query_per_kvhead: int = 8 // 2  # Should be (num_heads / num_kv_heads)

    # MoE configs
    n_routed_experts: int = 128
    n_activated_experts: int = 8
    dim: int = 128  # 2048 // 16
    moe_inter_dim: int = 48  # 768 // 16


@dataclass
class Qwen30B(BaseModelConfig):
    # Attention configs
    hidden_dim: int = 2048
    head_dim: int = 64
    num_heads: int = 32
    num_kv_heads: int = 4
    query_per_kvhead: int = 8  # Should be (num_heads / num_kv_heads)

    # MoE configs
    n_routed_experts: int = 128
    n_activated_experts: int = 8
    dim: int = (
        2048  # https://huggingface.co/Qwen/Qwen3-30B-A3B/blob/main/config.json#L12
    )
    moe_inter_dim: int = (
        768  # https://huggingface.co/Qwen/Qwen3-30B-A3B/blob/main/config.json#L19
    )


@dataclass
class SmallerMixtral8x7B(BaseModelConfig):  # 8x scaled down version for each dimension
    hidden_dim: int = 512  # 409/8
    head_dim: int = 128 // 4
    num_heads: int = 32 // 2
    num_kv_heads: int = 8 // 2
    query_per_kvhead: int = 4  # Should be (num_heads / num_kv_heads)

    n_routed_experts: int = 8
    n_activated_experts: int = 2
    dim: int = 512  # 4096/8
    moe_inter_dim: int = 1792  # 14336/8 (Can use tile size upto 256)


@dataclass
class Mixtral8x7B(BaseModelConfig):
    hidden_dim: int = 4096
    head_dim: int = 128
    num_heads: int = 32
    num_kv_heads: int = 8
    query_per_kvhead: int = 4  # Should be (num_heads / num_kv_heads)

    n_routed_experts: int = 8
    n_activated_experts: int = 2
    dim: int = 4096
    moe_inter_dim: int = (
        14336  # https://huggingface.co/mistralai/Mixtral-8x7B-Instruct-v0.1/blob/main/config.json#L11
    )


@dataclass
class Qwen1_5b(BaseModelConfig):
    hidden_dim: int = 2048
    head_dim: int = 128
    num_heads: int = 16
    num_kv_heads: int = 16
    query_per_kvhead: int = 1  # Should be (num_heads / num_kv_heads)

    n_routed_experts: int = 60
    n_activated_experts: int = 4
    dim: int = 2048
    moe_inter_dim: int = (
        1408  # https://huggingface.co/Qwen/Qwen1.5-MoE-A2.7B/blob/main/config.json
    )


@dataclass
class SmallerQwen1_5b(BaseModelConfig):
    hidden_dim: int = 2048 // 16
    head_dim: int = 128 // 8
    num_heads: int = 16 // 2
    num_kv_heads: int = 16 // 2
    query_per_kvhead: int = 1  # Should be (num_heads / num_kv_heads)

    n_routed_experts: int = 60
    n_activated_experts: int = 4
    dim: int = 2048 // 16
    moe_inter_dim: int = (
        1408
        // 11  # https://huggingface.co/Qwen/Qwen1.5-MoE-A2.7B/blob/main/config.json
    )

@dataclass
class WideHeadQwen1_5b(BaseModelConfig):
    """Isolates Scan parallelization: `head_dim=128` so the FlashAttention
    output accumulator's state is [1, 128] = 8 hardware tiles, giving the O
    `Scan` `num_contexts: 8` instead of `SmallerQwen1_5b`'s 1.

    Everything else is held at SmallerQwen1_5b's values, and `num_heads` is
    dropped to 1 so `hidden_dim == num_heads * head_dim` still holds at 128.
    That matters: the full `Qwen1_5b` (num_kv_heads=16, hidden_dim=2048)
    drives the QKV/MoE Bufferize parallel factors to n=16 and n=32, and the
    fabric only supports `parallel_n` 1..8 -- it fails program validation
    before bsc is even invoked. SmallerQwen1_5b already sits at n=8.
    """

    hidden_dim: int = 128
    head_dim: int = 128
    num_heads: int = 1
    num_kv_heads: int = 1
    query_per_kvhead: int = 1

    n_routed_experts: int = 60
    n_activated_experts: int = 4
    dim: int = 128
    moe_inter_dim: int = 1408 // 11
