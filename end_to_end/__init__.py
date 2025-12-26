from typing import TypedDict, List

import sympy


class AttentionSpec(TypedDict):
    stdev: int
    start: int
    end: int


class AttentionMetric(TypedDict):
    flops: int
    on_chip_mem_byte: int
    off_chip_traffic_byte_equation: sympy.Expr
    off_chip_traffic_byte: int
    allocated_flops: int


class MoeMetric(TypedDict):
    flops: int
    on_chip_mem_byte: int
    off_chip_traffic_byte: int
    allocated_flops: int


class ResultDict(TypedDict):
    model_name: str
    batch: int
    attention_spec: AttentionSpec
    attention_metric: AttentionMetric
    moe_metric: MoeMetric
    tracked_by_sim: List[str]
    cycles: int
