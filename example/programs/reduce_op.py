"""Generic iteration-graph `CombineProgram` and canonical `Reduce` op for STeP.

Follows the refactored associative-`Scan` signature style:
- The combine function is a pure expression DAG `(a, b) -> c` over generic field
  tuples; no tile shapes or model dimensions are hardcoded in the combine graph.
- All field shapes and dtypes are inferred from `inputs`.
- Neutral initializers are plain scalar constants per field.
- Temporal chunking (`chunk_factor="auto"` or static `int`) and spatial
  multi-shard topologies (`tree`, `linear`, `gather`) share the same node and
  the same `CombineProgram`.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Callable, List, Literal, Optional, Sequence, Tuple, Union
from networkx import MultiDiGraph

from step_py.datatype import Stream
from step_py.ops import StepOps, get_stream


@dataclass(frozen=True)
class Expr:
    """Handle to an SSA node inside a `CombineProgram` expression DAG."""
    builder: "CombineProgram"
    index: int


class CombineProgram:
    """Shape-generic expression DAG `(a, b) -> c` for `Reduce`.

    Algebraic properties (`associative`, `commutative`) are programmer
    contracts (not inferred by the compiler), matching the associative-`Scan`
    contract.
    """

    def __init__(self, arity: int, *, associative: bool = True, commutative: bool = True):
        if arity < 1:
            raise ValueError("CombineProgram arity must be >= 1")
        self.arity = arity
        self.associative = associative
        self.commutative = commutative
        self.ops: List[Tuple] = []
        self.outputs: List[int] = []

    def _push(self, op: Tuple) -> Expr:
        idx = len(self.ops)
        self.ops.append(op)
        return Expr(self, idx)

    def acc_fields(self) -> Tuple[Expr, ...]:
        return tuple(self._push(("acc", i)) for i in range(self.arity))

    def elem_fields(self) -> Tuple[Expr, ...]:
        return tuple(self._push(("elem", i)) for i in range(self.arity))

    def const(self, value: float) -> Expr:
        return self._push(("const", float(value)))

    def unary(self, op: str, arg: Expr) -> Expr:
        assert arg.builder is self
        return self._push(("unary", op, arg.index))

    def binary(self, op: str, lhs: Expr, rhs: Expr) -> Expr:
        assert lhs.builder is self and rhs.builder is self
        return self._push(("binary", op, lhs.index, rhs.index))

    @classmethod
    def from_fn(
        cls,
        fn: Callable[[Tuple[Expr, ...], Tuple[Expr, ...]], Tuple[Expr, ...]],
        *,
        arity: int,
        associative: bool = True,
        commutative: bool = True,
    ) -> "CombineProgram":
        prog = cls(arity, associative=associative, commutative=commutative)
        a = prog.acc_fields()
        b = prog.elem_fields()
        outs = fn(a, b)
        if isinstance(outs, Expr):
            outs = (outs,)
        if len(outs) != arity:
            raise ValueError(f"CombineProgram expected {arity} outputs, got {len(outs)}")
        prog.outputs = [e.index for e in outs]
        return prog

    def to_dict(self) -> dict:
        return {
            "arity": self.arity,
            "associative": self.associative,
            "commutative": self.commutative,
            "ops": self.ops,
            "outputs": self.outputs,
        }


# Ergonomic expression builders (mirroring `step_py.functions.tile_program`)
def add(a: Expr, b: Expr) -> Expr: return a.builder.binary("add", a, b)
def sub(a: Expr, b: Expr) -> Expr: return a.builder.binary("sub", a, b)
def mul(a: Expr, b: Expr) -> Expr: return a.builder.binary("mul", a, b)
def div(a: Expr, b: Expr) -> Expr: return a.builder.binary("div", a, b)
def maximum(a: Expr, b: Expr) -> Expr: return a.builder.binary("max", a, b)
def minimum(a: Expr, b: Expr) -> Expr: return a.builder.binary("min", a, b)
def exp(a: Expr) -> Expr: return a.builder.unary("exp", a)
def neg(a: Expr) -> Expr: return a.builder.unary("neg", a)
def rsqrt(a: Expr) -> Expr: return a.builder.unary("rsqrt", a)


StreamRef = Union[StepOps, Tuple[StepOps, int]]


class Reduce(StepOps):
    """Canonical associative/commutative tuple reduction over streams or shards.

    Shapes and dtypes are inferred directly from `inputs` (no redundant tile
    shapes required). Access reduced output fields via `(reduce_node, i)` or
    unpacking `m, l, o = Reduce(...)`.
    """

    def __init__(
        self,
        graph: MultiDiGraph,
        inputs: Sequence[StreamRef],
        combine: CombineProgram,
        neutral: Sequence[float],
        *,
        ctr: Optional[StreamRef] = None,
        rank: int = 1,
        chunk_factor: Union[int, Literal["auto"]] = "auto",
        spatial_topology: Optional[Literal["tree", "linear", "gather"]] = None,
        seq_tiles_hint: Optional[int] = None,
        feedforward_cycles_hint: Optional[int] = None,
        feedback_buffer: Optional[bool] = None,
        group_id: int = 0,
        _shard_inputs: Optional[List[Tuple[StreamRef, ...]]] = None,
    ):
        super().__init__(group_id=group_id)
        if _shard_inputs is None:
            shard_inputs = [tuple(inputs)]
        else:
            shard_inputs = [tuple(s) for s in _shard_inputs]

        for s in shard_inputs:
            if len(s) != combine.arity:
                raise ValueError(f"Reduce expected {combine.arity} fields per shard, got {len(s)}")
        if len(neutral) != combine.arity:
            raise ValueError(f"Reduce expected {combine.arity} neutral scalars, got {len(neutral)}")
        if chunk_factor != "auto" and (not isinstance(chunk_factor, int) or chunk_factor < 1):
            raise ValueError("chunk_factor must be 'auto' or an integer >= 1")
        if (chunk_factor == "auto" or chunk_factor > 1 or len(shard_inputs) > 1) and not (
            combine.associative and combine.commutative
        ):
            raise ValueError("Chunked or spatial Reduce requires associative=True and commutative=True")

        self.shard_inputs = shard_inputs
        self.combine = combine
        self.neutral = tuple(float(v) for v in neutral)
        self.ctr = ctr
        self.rank = rank
        self.chunk_factor = chunk_factor
        self.spatial_topology = spatial_topology
        self.seq_tiles_hint = seq_tiles_hint
        self.feedforward_cycles_hint = feedforward_cycles_hint
        self.feedback_buffer = feedback_buffer
        self.num_consumers = combine.arity

        # Infer output stream shapes & dtypes directly from the first shard's inputs.
        ref_streams = [get_stream(inp) for inp in shard_inputs[0]]
        self._stream: List[Stream] = []
        for st in ref_streams:
            out_shape = st.shape[:-rank] if rank > 0 else st.shape
            self._stream.append(Stream(stream_dtype=st.stream_dtype, shape=out_shape))

        graph.add_node(self)
        for shard in shard_inputs:
            for inp in shard:
                src = inp[0] if isinstance(inp, tuple) else inp
                graph.add_edge(src, self)
        if ctr is not None:
            src = ctr[0] if isinstance(ctr, tuple) else ctr
            graph.add_edge(src, self)

    @property
    def stream(self) -> Stream:
        raise ValueError("Reduce produces multiple output streams; use `(reduce_node, i)` or unpack")

    def stream_idx(self, idx: int) -> Stream:
        return self._stream[idx]

    @property
    def stream_list(self) -> List[Stream]:
        return self._stream

    @property
    def input(self) -> StreamRef:
        return self.shard_inputs[0][0]

    @property
    def input_list(self) -> List[StreamRef]:
        ins: List[StreamRef] = [inp for shard in self.shard_inputs for inp in shard]
        if self.ctr is not None:
            ins.append(self.ctr)
        return ins

    def replace_input(self, org_input: StreamRef, new_input: StreamRef):
        self.shard_inputs = [
            tuple(new_input if x == org_input else x for x in shard)
            for shard in self.shard_inputs
        ]
        if self.ctr == org_input:
            self.ctr = new_input

    def off_chip_traffic(self) -> int:
        return 0

    def on_chip_requirement(self) -> int:
        return 0

    def __iter__(self):
        """Allow ergonomic tuple unpacking: `m, l, o = Reduce(...)`."""
        return ((self, i) for i in range(self.combine.arity))

    @classmethod
    def across_shards(
        cls,
        graph: MultiDiGraph,
        shards: Sequence[Sequence[StreamRef]],
        combine: CombineProgram,
        neutral: Sequence[float],
        *,
        topology: Literal["tree", "linear", "gather"] = "tree",
        group_id: int = 0,
    ) -> "Reduce":
        if not shards:
            raise ValueError("Reduce.across_shards requires at least one shard")
        return cls(
            graph,
            inputs=shards[0],
            combine=combine,
            neutral=neutral,
            ctr=None,
            rank=0,
            chunk_factor=1,
            spatial_topology=topology,
            group_id=group_id,
            _shard_inputs=[tuple(s) for s in shards],
        )
