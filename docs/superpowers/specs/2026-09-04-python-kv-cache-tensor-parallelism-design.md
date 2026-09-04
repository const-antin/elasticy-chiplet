# Python-Level KV-Cache Tensor Parallelism

Date: 2026-09-04

## Goal

Add explicit head-dimension tensor parallelism to the K and V cache paths used by
`step_tl/end_to_end/dynamic_combined_elasticy_tp.py`. The Python graph must show
one cache address-generator/load chain and one cache store per shard. Cache
shards remain separate through their batched GEMVs; the graph must not
reconstruct a full K or V cache tile before computation.

The first version supports the existing default single-shot softmax path only.
The online-softmax/FlashAttention scan path remains unchanged and rejects cache
TP degrees greater than one with a clear error.

## Public API

`run_dynamic_layer` gains independent, default-preserving parameters:

```python
k_cache_tp_degree: int = 1
v_cache_tp_degree: int = 1
```

The values flow through `build_static` and into
`build_flashattn_graph_unpar`. The names describe the whole cache path, rather
than only reads, because matching writes are sharded as well.

Degree one must select the current implementation directly and add no split,
broadcast, merge, or reduction nodes.

The first supported hardware-target degrees are 1 through 4. Each degree must
divide `head_dim`, and the resulting shard width must be a multiple of the
16-column hardware tile. Boolean values, zero, negative values, unsupported
degrees, and non-divisible configurations are rejected before graph creation.

## Cache Layout and Control

K and V backing tensors are split into contiguous slices along their final
`head_dim` dimension. Each slice is a separate cache image with shape
`[..., head_dim / degree]`. Because each image has the same logical row layout,
every shard uses the same request index, sequence length, and cache row offset;
no shard-dependent address arithmetic is needed inside `KvCacheRead`.

The Python graph explicitly broadcasts `idx`, `seq_len`, and other shared cache
controls. Each branch contains its own:

```text
CacheReadAddrGen -> RandomOffChipLoad
```

This preserves the existing `ContractKvReads` pattern, producing one hardware
`KvCacheRead` IO node per Python shard. Each branch also owns its append/update
pipeline and a `RandomOffChipStore` targeting the matching shard image. Thus a
new K or V value written during one decode iteration is visible to the same
read shard on the next iteration.

## Splitting Live Tiles

The live query, key, and value streams arrive with a full head-width logical
tile. A reusable helper expresses a column split in the Python graph using:

```text
RetileStreamify(split_row=False, chunk=head_dim / degree)
    -> Parallelize(num_consumers=degree)
```

The helper preserves all outer request and KV-head dimensions and gives each
output one `[rows, head_dim / degree]` tile per original logical tile. Query and
key use the K degree; value uses the V degree. Degree one returns the original
stream unchanged.

## K Path: Row-Parallel QK

Each K cache shard is independently loaded, has the matching live key shard
appended, and remains sharded through QK:

```text
Q_i -> RepeatRef(K_i) -> Matmul(Q_i, K_i^T) -> partial_score_i
```

Every partial score has the normal
`[query_per_kvhead, tile_N]` tile shape. A balanced tree of element-wise `Add`
nodes reduces the partial scores before the existing exponentiation/softmax
path. The reduced score stream has the same stream and tile shape as the
degree-one QK result.

## V Path: Column-Parallel PV

Each V cache shard is independently loaded in the existing transposed form,
has the matching live value shard appended, and remains sharded through PV.
The common softmax probability stream is explicitly broadcast to all branches:

```text
P -> Broadcast -> MatmulAccum(P, V_i^T) -> output_i
```

Each branch produces `[query_per_kvhead, head_dim / v_degree]`. A
`StaticReassemble` switches once per output tile and interleaves branches in
`(request, KV head, shard)` order. Its declared stream shape is restored to
`[request, num_kv_heads * v_degree]`; the tile remains shard-width. The existing
O-projection preparation then row-streamifies and column-accumulates these
adjacent shard tiles, naturally reconstructing each full head and the full
hidden width. No pre-GEMV V reassembly is introduced.

The probability broadcast is intentionally skinny: it carries
`query_per_kvhead * tile_N` elements per sequence block, while aggregate V
reads carry `tile_N * head_dim`. For the initial Qwen configuration
(`query_per_kvhead=1`, degree 2), the incremental copy is a small fraction of
V-cache traffic.

## Example Configuration

The parent `example/programs/dynamic_combined_elasticy_tp.py` wrapper opts into
degree-two K and V cache TP. It supplies a consistent wider small-Qwen model
configuration with `head_dim=32`, so each shard is exactly one 16-column
hardware tile. Related dimensions such as `hidden_dim` and `dim` are adjusted
to preserve the model invariants; the shared model-config classes are not
globally mutated.

## Errors and Compatibility

- Existing callers remain unchanged because both degrees default to one.
- Degree one takes the old graph-building branch rather than constructing
  singleton parallel machinery.
- Non-unit cache TP with `online_softmax=True` raises `NotImplementedError`
  explaining that sharded O-scan state is not part of this version.
- K and V degrees are independent and may differ when both configurations pass
  width and hardware constraints.
- Cache-branch helpers assert that all shard streams have identical outer
  shapes and expected shard tile widths before creating GEMVs or merges.

## Verification

Implementation proceeds test-first. Verification covers:

1. Unit tests for degree validation and degree-one graph identity/no-op
   behavior.
2. Graph-structure tests showing one K/V load and store per shard, explicit
   live-tile splits, a K partial-score add tree, a skinny probability
   broadcast, and a post-PV `StaticReassemble`.
3. Shape/order tests for batched and higher-order streams, including different
   K and V degrees.
4. Numerical PyTorch reference checks proving that summed sharded QK equals
   full QK and concatenated sharded PV equals full PV.
5. The focused `step_tl` test suite and regression tests for the unchanged
   degree-one path.
6. The exact parent flow
   `python3.11 scripts/run_flow.py dynamic_combined_elasticy_tp -cd --dfsim-timeout-secs 60`,
   requiring successful compile, all DFSIM nodes terminated, and zero error or
   shape-mismatch records.
7. Generated BSV inspection and compilation, confirming that each Python cache
   shard becomes a distinct `KVReadCfg`/`KVWriteCfg` with shard-width shapes and
   independently routed IO nodes.

The implementation is complete only when both degree-one regression behavior
and degree-two end-to-end behavior satisfy these checks.
