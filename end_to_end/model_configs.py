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
class Mixtral8x7B:
    hidden_dim = 4096
    head_dim = 128
    num_heads = 32
    num_kv_heads = 8
    query_per_kvhead = 4  # Should be (num_heads / num_kv_heads)
