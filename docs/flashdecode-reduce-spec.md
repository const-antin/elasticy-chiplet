# Canonical `Reduce` Node & `t_st`-Free FlashDecode Lowering

## 1. Motivation

Previously, FlashDecode was hand-wired on two separate layers:
1. **Local recurrence + chunk merge** (`step_tl/src/step_py/kernels/online_softmax.py`): three coupled `Scan` nodes (`scan_m`, `scan_l`, `scan_o`), `TakeLast` filtering on `t_st`, manual passthrough `Bufferize -> Streamify -> Flatten` fast-path buffering to avoid reconvergent deadlocks, and special-case `chunked_finals_*` graph walks in `Downtiler`.
2. **Spatial inter-chiplet merge** (`step_tl/src/step_py/kernels/attention.py`): three separate Python-level merge builders (`tree`, `linear`, `gather`) duplicating the same associative/commutative `(m, l, O)` combine operator.

Online-softmax is a **commutative monoid** on `(m, l, O)` with neutral element `(-3.3895314e38, 0, 0)`:
$$m = \max(m_a, m_b), \quad w_a = e^{m_a - m}, \quad w_b = e^{m_b - m}, \quad l = l_a w_a + l_b w_b, \quad O = O_a w_a + O_b w_b.$$
Computing per-block `(m_j, l_j, O_j)` feed-forward *before* the reduction turns **every** reduction stage — temporal KV accumulation, intra-chiplet chunking, live-token merge, sink merge, and spatial inter-chiplet reduction — into the **exact same canonical `Reduce` operation**.

---

## 2. STeP / `step_tl` Specification (Generic Iteration Graph)

Following the refactored associative-`Scan` signature style, `Reduce` takes a **shape-generic expression DAG** (`CombineProgram`) with programmer-declared algebraic contracts (`associative`, `commutative`) and scalar neutral initializers. No tile shapes or attention-specific opcodes appear in the combine graph or compiler:

```python
from programs.reduce_op import CombineProgram, Reduce, add, exp, maximum, mul, sub

def combine(a, b):
    (ma, la, oa), (mb, lb, ob) = a, b
    m = maximum(ma, mb)
    wa = exp(sub(ma, m))
    wb = exp(sub(mb, m))
    return (m, add(mul(wa, la), mul(wb, lb)), add(mul(wa, oa), mul(wb, ob)))

merge_prog = CombineProgram.from_fn(combine, arity=3, associative=True, commutative=True)

# Temporal FlashDecode (shapes inferred from m_j, l_j, o_j):
m_out, l_out, o_out = Reduce(
    graph,
    inputs=(m_j, l_j, o_j),
    combine=merge_prog,
    neutral=(-3.3895313892515355e38, 0.0, 0.0),
    ctr=seq_len_tiles,
    rank=1,
    chunk_factor="auto",
    group_id=group_id_attn,
)

# Spatial inter-chiplet merge (exact same CombineProgram):
m_glob, l_glob, o_glob = Reduce.across_shards(
    graph,
    shards=shard_partials,
    combine=merge_prog,
    neutral=(-3.3895313892515355e38, 0.0, 0.0),
    topology="tree",  # "tree" | "linear" | "gather"
    group_id=merge_group,
)
```

See [reduce_op.py](../example/programs/reduce_op.py) and [reduce_flash_decode.py](../example/programs/reduce_flash_decode.py).

### Proposed `step_perf_ir/proto/ops.proto` Extension

```protobuf
message CombineOp {
  oneof kind {
    uint32 acc_field  = 1;
    uint32 elem_field = 2;
    float  const_f32  = 3;
    // unary: op_code in {EXP, NEG, RSQRT}, arg = expr index
    // binary: op_code in {ADD, SUB, MUL, DIV, MAX, MIN}, lhs/rhs = expr indices
  }
}

message Reduce {
  repeated uint32 input_ids          = 1; // flattened shard_count * arity
  uint32          shard_count        = 2; // 1 for temporal, >1 for spatial
  uint32          arity              = 3;
  optional uint32 ctr_id             = 4;
  repeated CombineOp combine_ops     = 5;
  repeated uint32 combine_outputs    = 6;
  repeated float  neutral_f32        = 7;
  bool            associative        = 8;
  bool            commutative        = 9;
  uint32          reduce_rank        = 10;
  uint32          chunk_factor       = 11; // 0 = auto
  optional string spatial_topology   = 12; // "tree" | "linear" | "gather"
  optional uint32 seq_tiles_hint     = 13;
  optional bool   feedback_buffer    = 14;
}
```

---

## 3. `t_st`-Free Hardware & Runtime Design (`Select.emit_final`)

Previously, `Select` incremented `t_st` on `is_last_step` solely so a downstream `TakeLast` could filter the final logical tile (`t_st >= rank`), while `Select` discarded the final feedback tile in `AwaitingDiscard`.

Adding a 1-bit `emit_final` mode to `SelectConfig` eliminates both `t_st` and `TakeLast` from `Reduce`:
- **Hardware (`Configs.bsv`, `MetaDecode.bsv`, `MetaComplexControl.bsv`, `UnifiedMeta.bsv`, `Select.bsv`):**
  - Reuses the existing secondary output port (`index_output_idx`, zero new physical ports).
  - In `AwaitingDiscard`, forwards the final feedback tile on lane 1 instead of discarding it.
  - Skips `t_st` bumping on `is_last_step` (`t_st` stays `0` on every tile).
  - Emits `Tag_EndToken` on both lanes once `all_contexts_drained()` holds.
- **Runtime (`rustsim/df/operators/select.rs`, `rustsim/fabric/{configs,fabric_builder,elements/meta}.rs`, `rustsim/prepack_df_sim.rs`):**
  - Mirrors hardware 1:1 (`Select::new_with_contexts_and_final`).
- **Compiler (`nodes::Select`, `config_gen/{config,bsv}.rs`):**
  - Emits `emit_final: True` in `PackedConfigs.bsv`.
  - Removes `TakeLast` from all 3 loops and removes the feedback `Broadcast` from `l` and `O` loops.

---

## 4. Canonical Compiler Lowering Passes

Wired in `compiler/src/bin/pnr.rs` immediately before `Downtiler::downtile` (`compiler/src/compiler/passes/rewrites/reduce_lower.rs`):

1. **`SpatialReducePass` (`lower_spatial_reduces`):** Lowers multi-shard `Reduce` nodes into `Tree`, `Linear`, or `Gather` using `emit_combine_dag` (no attention-specific code).
2. **`ChooseReduceChunkingPass` (`choose_reduce_chunking`):** Statically resolves `ReduceChunking::Auto` and `feedback_buffer` using an **analytical cost model** parameterized by measured `PMU_SCAN` latencies (no compile-time benchmark sweep):
   - Physical tile folds: $S_f = \lceil r_f / P \rceil \cdot \lceil c_f / P \rceil$, $S_{\max} = \max_f S_f$.
   - Effective step time: $T_{\text{step}}(C) = \max(T_{\text{ff}}, L(C) / C)$ with $L_{\text{no\_buf}} = 17$, $L_{\text{with\_buf}} = 21$.
   - Hard bounds: $C \le \min(\lfloor 255 / S_{\max} \rfloor,\; \lfloor B_{\text{PMU}} / S_{\max} \rfloor,\; N_{\text{tiles}})$.
   - Minimizes $\text{Cost}(C) = \lceil N / C \rceil \cdot C \cdot T_{\text{step}}(C) + \mathbb{I}[C > 1](L_{\text{merge}} + c_{\text{merge}} C S_{\max})$.
   - Sets `feedback_buffer = (S_max * C > net_credit_depth)`.
3. **`ChunkedReducePass` + `LowerReduceToHardwarePass` (`lower_temporal_reduces`):**
   - Trivial 1-field `Add` / single-tile `Max` (`C=1`) → `nodes::Accum`.
   - General `CombineProgram` → `arity` `Select(emit_final=true)` rings + generic `emit_combine_dag` (splitting `m_new` fanout into a 2-way inner `Broadcast` + outer `Broadcast` so every recurrence stays within the 4-lane `PMU_SCAN` budget).
   - For `C > 1`: emits a second serial `C=1` `Reduce` epilogue using the exact same `CombineProgram` (zero reconvergent diamond, zero fast-path bufferizes, zero `t_st`).

---

## 5. Benchmarks & Hardware Verification

### 5.1 Real Bluespec Hardware (`PMU_SCAN` 15-Stage 4-Lane Pipeline, `fastbsc` Bluesim)

Measured with `hardware/test/scan-pmu/ReducePMUPipelineBench.bsv` (256 invocations × 8 steps = 2,048 state updates, stationary window = 1,536 updates, zero off-chip PMU spills) and `hardware/test/scan-pmu/EmitFinalSelectTest.bsv` (`PASS emit_final Select C=2 K=4 N=3 primary=12 finals=4 t_st=0 cycles=19`):

| Recurrence | Contexts `C` | Baseline `Scan+TakeLast` (`t_st`) | Canonical `Reduce` (`Select.emit_final`, `t_st=0`) | Steady-State Mean II | Active Meta Units in `PMU_SCAN` |
|---|---:|---:|---:|---:|---|
| `m`-loop | 1 | 35,991 cyc | **34,840 cyc** | **17.000** | 3 vs 4 (`TakeLast` removed) |
| `m`-loop | 2 | 17,433 cyc | **17,433 cyc** | **8.500** | 3 vs 4 |
| `m`-loop | 8 | 4,383 cyc | **4,383 cyc** | **2.125** | 3 vs 4 |
| `m`-loop | 16 | 2,215 cyc | **2,215 cyc** | **1.062** | 3 vs 4 |
| `m`-loop | 32 | 2,108 cyc | **2,108 cyc** | **1.000** | 3 vs 4 |
| `m`-loop | 64 | 2,140 cyc | **2,140 cyc** | **1.000** | 3 vs 4 |
| `l`/`O`-loop | 1 | 34,840 cyc | **34,840 cyc** | **17.000** | 1 vs 3 (`Broadcast` + `TakeLast` removed) |
| `l`/`O`-loop | 2 | 17,433 cyc | **17,433 cyc** | **8.500** | 1 vs 3 |
| `l`/`O`-loop | 8 | 4,383 cyc | **4,383 cyc** | **2.125** | 1 vs 3 |
| `l`/`O`-loop | 16 | 2,215 cyc | **2,215 cyc** | **1.062** | 1 vs 3 |
| `l`/`O`-loop | 32 | 2,108 cyc | **2,108 cyc** | **1.000** | 1 vs 3 |
| `l`/`O`-loop | 64 | 2,140 cyc | **2,140 cyc** | **1.000** | 1 vs 3 |

Dual-issuing `emit_final` (feedback input 1 → lane 1) concurrently with the next invocation's step-0 fill (trigger/ctr → lane 0) in `MetaComplexControl.bsv` eliminates the 1-cycle-per-invocation bubble (improving steady-state II from `1.125` to exact **`1.000`**).

### 5.2 Compiler Lowering Performance & `PMU_SCAN` Packing (`compiler/tests/flashdecode_reduce_bench.rs`)

| Config | Chosen `C*` | `feedback_buffer` | Nodes In → Out | `TakeLast` | `PMU_SCAN` Groups | Lowering Time |
|---|---:|:---:|---:|---:|---:|---:|
| GPT-OSS `C=1` | 1 | `true` | 2 → 30 | 0 | **3 / 3** | 46.2 µs |
| GPT-OSS `C=4` | 4 | `true` | 2 → 56 | 0 | **3 / 3** | 13.9 µs |
| GPT-OSS `C=8` | 8 | `true` | 2 → 56 | 0 | **3 / 3** | 14.3 µs |
| GPT-OSS `Auto (N=2)` | 1 | `false` | 2 → 27 | 0 | — | 10.6 µs |
| GPT-OSS `Auto (N=128)` | 4 | `false` | 2 → 53 | 0 | — | 14.0 µs |
| Qwen128 `Auto (N=128)` | 4 | `true` | 2 → 56 | 0 | **3 / 3** | 17.1 µs |
| Dynamic `Auto (N=?)` | 8 | `true` | 2 → 56 | 0 | **3 / 3** | 15.9 µs |
| Spatial `SP=8` (`Tree`) | — | — | 1 → 130 | 0 | — | 133.5 µs |
| Spatial `SP=8` (`Linear`) | — | — | 1 → 130 | 0 | — | 78.7 µs |
| Spatial `SP=8` (`Gather`) | 1 | `true` | 1 → 33 | 0 | **3 / 3** | 13.1 µs |

### 5.3 E2E Numerical Accuracy & DAM Dataflow Cycles

All workloads match FP64 attention reference to `< 6.24e-8` max abs error with `t_st == 0` on every tile (including ragged lengths `T=33, 63`, extreme negative scores `-25.0`, and back-to-back multi-invocation resets):
- `T=128, C=1`: Baseline `523 cyc` vs Canonical `Reduce` **`522 cyc`** (`1.00x`, err `4.66e-9`)
- `T=128, C=4`: Baseline `147 cyc` vs Canonical `Reduce` **`155 cyc`** (`0.95x`, err `6.24e-8`; +8 cyc from serial `C=4` monoid epilogue which eliminates the reconvergent diamond and all `Accum` rank/`t_st` hacks)
- `T=128, C=8`: Baseline `151 cyc` vs Canonical `Reduce` **`171 cyc`** (`0.88x`, err `3.73e-9`)
- Multi-invocation `(1, 17, 33-neg)` `C=1/4/8`: PASS in `214 / 87 / 115` cycles (`t_st == 0`).

### 5.4 Diverse Reductions Generalization Suite (`verify_diverse_reductions_numerics_and_pmu_scan`)

| Reduction | Arity | Chunking | Nodes In → Out | `PMU_SCAN` Groups | Lowering Time | DAM Numerics (`t_st=0`) |
|---|---:|---|---:|---:|---:|---|
| `LogSumExp` `(m, l)` | 2 | `C=8` | 2 → 39 | **2 / 2** | 213.5 µs | — |
| `Sum + SumSq` (LayerNorm) | 2 | `C=8` | 2 → 19 | **2 / 2** | 23.6 µs | EXACT (`N=63`, `C=1/4/8`) |
| `Max` (single-tile) | 1 | `C=1` | 2 → 2 (`Accum`) | 0 / 0 | 6.2 µs | EXACT (`N=63`) |
| `Max` (chunked) | 1 | `C=8` | 2 → 9 | **1 / 1** | 11.5 µs | EXACT (`N=63`, `C=1/4/8`) |
| `Min` (chunked) | 1 | `C=8` | 2 → 9 | **1 / 1** | 15.5 µs | EXACT (`N=63`, `C=1/4/8`) |
| `Add` (chunked) | 1 | `C=8` | 2 → 9 | **1 / 1** | 7.6 µs | EXACT (`N=63`, `C=1/4/8`) |
| `Affine` `(c*a, c*b+d)` (`comm=false`) | 2 | `Auto → C=1` | 2 → 13 | **2 / 2** | 6.5 µs | EXACT (`N=16`, 52 cyc) |

### 6. Legacy FlashDecode-Specific Compiler Code Removed (~750+ LOC deleted)

- `compiler/src/compiler/passes/downtiler.rs`: removed `chunked_takelast_indices`, `chunked_finals_chunk_factor`, `chunked_finals_accum_ids`, `chunked_finals_repeat_ids`, `derive_chunked_finals_bufferize_ranks`, `HWSIM_CHUNKED_*` env knobs, and `Scan::chunk_factor` context-multiplication special cases.
- `compiler/src/compiler/graph/nodes.rs`: removed `Scan::chunk_factor` (chunking now lives exclusively on canonical `nodes::Reduce`).
- `compiler/src/step_perf_parser.rs`: removed `HWSIM_SCAN_CHUNK_FACTOR`, `proto_chunk_factor` division on `Scan`, and `HWSIM_TAKELAST_RANK`.
- `compiler/src/phased_pnr.rs`: removed `HWSIM_RECONV_CHUNKED_ONLY` / `derives_from_chunked_tap`.


