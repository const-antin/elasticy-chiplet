from dataclasses import dataclass


@dataclass
class SmallerQwen30B:  # 16x scaled down version for each dimension
    # Attention configs
    hidden_dim = 2048 // 16
    head_dim = 64 // 4
    num_heads = 32 // 4
    num_kv_heads = 4 // 2
    query_per_kvhead = 8 // 2  # Should be (num_heads / num_kv_heads)

    n_routed_experts = 128
    n_activated_experts = 8
    dim = 128  # 2048 // 16
    moe_inter_dim = 48  # 768 // 16


@dataclass
class Qwen30B:
    # Attention configs
    hidden_dim = 2048
    head_dim = 64
    num_heads = 32
    num_kv_heads = 4
    query_per_kvhead = 8  # Should be (num_heads / num_kv_heads)

    # MoE configs
    n_routed_experts = 128
    n_activated_experts = 8
    dim = 2048  # https://huggingface.co/Qwen/Qwen3-30B-A3B/blob/main/config.json#L12
    moe_inter_dim = (
        768  # https://huggingface.co/Qwen/Qwen3-30B-A3B/blob/main/config.json#L19
    )


@dataclass
class Mixtral8x7B:
    hidden_dim = 4096
    head_dim = 128
    num_heads = 32
    num_kv_heads = 8
    query_per_kvhead = 4  # Should be (num_heads / num_kv_heads)
