"""Shared layer/reference configuration; lengths describe one drafting step."""
from dataclasses import dataclass, fields
import math

CHECKPOINT = 'z-lab/Qwen3-4B-DFlash-b16'
PUBLISHED = dict(hidden_size=2560, query_heads=32, kv_heads=8, head_dim=128,
                 intermediate_size=9728, block_length=16, rope_theta=1_000_000.,
                 rms_norm_eps=1e-6)


@dataclass(frozen=True)
class Config:
    schedule: str = 'unrolled'
    tensor_parallel: int = 1  # experimental explicit sharding; not checkpoint architecture
    mlp_partition: str = 'reduction'
    attention_parallel: int = 1  # independent streamed head lanes
    attention_weight_groups: int = 1  # separate output-weight readers per lane
    q_head_groups: int = 1  # independent Q-weight readers and output-head lanes
    kv_head_groups: int = 1  # K/V compute lanes fed by one reader per projection
    batch_size: int = 1
    isl: int = 64
    context_length: int | None = None
    block_length: int = 16  # one anchor plus 15 mask positions
    hidden_size: int = 2560
    query_heads: int = 32
    kv_heads: int = 8
    head_dim: int = 128
    intermediate_size: int = 9728
    position_offset: int = 0  # absolute position of the first context token
    rope_theta: float = 1_000_000.
    rms_norm_eps: float = 1e-6
    dtype: str = 'bfloat16'

    def __post_init__(self):
        if self.context_length is None:
            object.__setattr__(self, 'context_length', self.isl)
        nonnegative = {'isl', 'context_length', 'position_offset'}
        for f in fields(self):
            if f.name in {'dtype', 'schedule', 'mlp_partition', 'rope_theta', 'rms_norm_eps'}:
                continue
            value = getattr(self, f.name)
            minimum = 0 if f.name in nonnegative else 1
            if type(value) is not int or value < minimum:
                raise ValueError(f'{f.name} must be an integer >= {minimum}')
        if self.context_length < self.isl:
            raise ValueError('context_length must be >= isl for full-history attention')
        if self.query_heads % self.kv_heads:
            raise ValueError('query_heads must be divisible by kv_heads')
        if self.schedule not in {'unrolled', 'rolled', 'rolled-staged'}:
            raise ValueError('schedule must be unrolled, rolled or rolled-staged')
        if self.query_heads % self.attention_parallel:
            raise ValueError('query_heads must be divisible by attention_parallel')
        if self.attention_weight_groups not in (1, self.attention_parallel):
            raise ValueError('attention_weight_groups must be 1 or attention_parallel')
        if self.query_heads % self.q_head_groups:
            raise ValueError('query_heads must be divisible by q_head_groups')
        if self.kv_heads % self.kv_head_groups:
            raise ValueError('kv_heads must be divisible by kv_head_groups')
        if self.q_head_groups != 1 and not self.schedule.startswith('rolled'):
            raise ValueError('q_head_groups requires a rolled schedule')
        if self.kv_head_groups != 1 and not self.schedule.startswith('rolled'):
            raise ValueError('kv_head_groups requires a rolled schedule')
        if self.attention_parallel != 1 and not self.schedule.startswith('rolled'):
            raise ValueError('attention_parallel requires a rolled schedule')
        if self.mlp_partition not in {'reduction', 'intermediate'}:
            raise ValueError('mlp_partition must be reduction or intermediate')
        if self.mlp_partition == 'intermediate':
            if self.schedule != 'rolled-staged' or self.intermediate_size % (16*self.tensor_parallel):
                raise ValueError('Intermediate partition requires rolled-staged and tile-aligned channel shards')
        if self.head_dim % 2:
            raise ValueError('head_dim must be even for split-half RoPE')
        for name in ('rope_theta', 'rms_norm_eps'):
            value = getattr(self, name)
            if not isinstance(value, (int, float)) or not math.isfinite(value) or value <= 0:
                raise ValueError(f'{name} must be finite and positive')
        if self.dtype not in {'float32', 'bfloat16', 'float16'}:
            raise ValueError('dtype must be float32, bfloat16 or float16')

    @classmethod
    def small(cls):
        return cls(isl=5, hidden_size=24, query_heads=4, kv_heads=2,
                   head_dim=8, intermediate_size=40, dtype='float32')

    @property
    def query_width(self):
        return self.query_heads * self.head_dim

    @property
    def kv_width(self):
        return self.kv_heads * self.head_dim

    @property
    def shapes(self):
        b, c, d, h = self.batch_size, self.context_length, self.block_length, self.hidden_size
        return dict(draft=(b, d, h), context=(b, c, h),
                    q=(b, self.query_heads, d, self.head_dim),
                    kv=(b, self.kv_heads, c+d, self.head_dim),
                    scores=(b, self.query_heads, d, c+d),
                    mlp=(b, d, self.intermediate_size), output=(b, d, h))

    @property
    def checkpoint_architecture_matches(self):
        return not self.architecture_overrides

    @property
    def architecture_overrides(self):
        return {k: getattr(self, k) for k, v in PUBLISHED.items() if getattr(self, k) != v}

    def require_simulator_dtype(self):
        if self.dtype != 'float32':
            raise NotImplementedError(
                f'STeP numerical simulator supports float32 only, requested {self.dtype}. '
                'Select --dtype float32 explicitly for a float32 architecture check; '
                'this does not validate checkpoint bfloat16 arithmetic.')
