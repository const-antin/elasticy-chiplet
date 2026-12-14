"""Explicit evaluation precision variants; historical quantized path is preserved."""
import torch
from pathlib import Path
import sys
sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
from evaluation_policy import BF16_VARIANT, LEGACY_VARIANT, variant_metadata, assert_bf16_graph
LEGACY = LEGACY_VARIANT
BF16 = BF16_VARIANT
METADATA_KEYS = frozenset(("indices","ids","hash_ids","candidate_mask","candidate_state",
                           "candidate_pool","id_tail","global_ids","addresses"))

def check_variant(value):
    if value not in (LEGACY, BF16):
        raise ValueError(f'unknown precision variant: {value}')
    return value

def stored_bf16(value):
    """BF16-valued floating storage in FP32 containers for existing kernels.

    Integer/bool tensors and Python IDs are never converted. Candidate-state
    pairs containing integer IDs in floating lanes must remain outside this
    helper; they are metadata rather than model floating storage.
    """
    if isinstance(value, torch.Tensor):
        return value.to(torch.bfloat16).float() if value.is_floating_point() else value
    if isinstance(value, dict):return {k:v if k in METADATA_KEYS else stored_bf16(v) for k,v in value.items()}
    if isinstance(value, tuple):return tuple(stored_bf16(v) for v in value)
    if isinstance(value, list):return [stored_bf16(v) for v in value]
    return value

def model_inputs(precision_variant, *values):
    check_variant(precision_variant)
    return tuple(stored_bf16(v) for v in values) if precision_variant == BF16 else values

def contract(precision_variant):
    result=variant_metadata(precision_variant)
    result['native_container']='FP32; physical payload and useful BF16 storage are distinct'
    return result


def audit_serialized_graph(graph):
    result=assert_bf16_graph(graph)
    result.update(useful_floating_element_bytes=2,quantization_scale_bytes=0,
                  caveat='Useful BF16 storage contract; serializer containers and physical padding audited separately')
    return result
