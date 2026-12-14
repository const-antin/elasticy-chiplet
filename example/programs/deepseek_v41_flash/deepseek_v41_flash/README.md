# DeepSeek V4.1 Flash — sequential STeP backbone layers

`window_layer.build_variant(layer_id, ...)` implements all eight distinct
language-backbone layer variants from the pinned official release. The historical
filename is retained; it now includes compressed attention and reindexing too.

| Representative | Variant | Other identical layer structures |
|---|---|---|
| 0 | window | — |
| 1 | window + Engram | — |
| 2 | ratio-2 KV/index source | 8 |
| 3 | ratio-2 reuse | 4–7,9–13,15–19 |
| 14 | ratio-2 source + Engram | — |
| 20 | ratio-1 source + candidate generation | — |
| 21 | ratio-1 reuse | 22,23,25–27,29–31,33–35,37–39 |
| 24 | ratio-1 candidate-filtered reindex | 28,32,36 |

The graphs use ordinary STeP loads, maps, shuffle, reduction, and stores.
`WideTopKMultihot` uses the existing serialized TopK op with the evaluation's wider
numeric backend; it does not claim wide physical-selector lowering.

Implemented computation includes single-pass hyperconnections, 20 Sinkhorn
iterations, low-rank Q, RoPE/YaRN, shared K=V latent attention with one sink per
head, grouped low-rank O and inverse rotation, live MoE selection, full-tensor
runtime expert weight reads, shared FFN, and clamped SwiGLU. Source layers update
incremental compressor state and produce compressed-KV/index-K writes. The newest
compressed slot is replaced by graph-generated data before selection/attention.
Engram consumes runtime hash-ID metadata and performs actual random table reads;
rows are not pre-gathered. Token hashing is outside the layer boundary, as in the
official model. Candidate selection pins the newest partially filled block.

## Precision and validation scope

Parameters and arithmetic are widened to FP32, but explicit activation/cache
quantization is preserved: index Q/K use FP4/E8M0 block32, compressed KV uses
FP4/E4M3 block16, and window KV and grouped-O inputs use FP8/E8M0 block32.
BF16 result casts and packed weight formats are not reproduced, so this is not
bit-exact checkpoint inference. Numeric tests execute native
STeP with real random data and compare against independent eager equations
ported from the pinned reference. The full-layer oracle now executes the actual
pinned `Indexer.forward` AST, with a CPU implementation of its GPU quantizer.
Independent AST checks also execute official RoPE/YaRN, Compressor, Gate,
candidate selection, and hyperconnection pre/post methods. Each of the eight
variant tests keeps released router width384/top6 and32 indexer heads while
scaling hidden dimensions. Additional native
tests exercise top512 indexing, Engram, incremental compression, and Sinkhorn.
Full production shapes construct for all eight variants using meta tensors at
ISL2048; these are shape checks, not production-size numeric execution.

Persistent state is explicit at the layer boundary: window KV, compressed KV,
index K, previous compressor slots, incoming hyperconnection pre-mix, and reused
indices/candidate masks. Stores return updated state and next pre-mix. A whole
multilayer recurrent driver has not been tested.

## Reproduce

From the integrated repository root, with the shared numeric-backend patches:

```sh
PYTHONPATH=/tmp/frontier-models-native-v4:/Users/hossfeld/git/kunle/elasticy-chiplet/step_tl/src:/Users/hossfeld/git/kunle/elasticy-chiplet/step_tl/src/proto:/Users/hossfeld/git/kunle/elasticy-chiplet/step_tl \
 /tmp/chiplet-gather-venv/bin/python -m pytest -q \
 investigations/frontier-models-20261020/deepseek_v41_flash/test_graphs.py \
 investigations/frontier-models-20261020/deepseek_v41_flash/test_window_layer.py \
 investigations/frontier-models-20261020/deepseek_v41_flash/test_official.py
```

See `test-results.txt` and `status.json` for the latest evidence and boundaries.
`sources/provenance.json` records the exact official revision and file hashes;
the downloaded reference sources and MIT license are included.

The sequential graph remains a reference implementation; the spatial path below
replaces its selected-KV packing and context-sized candidate mask. Physical
lowering and hardware timing remain a later gate.
Vision and DSpark are separately identified and not counted as implemented here.

## Independent audit findings and reference limits

The independent AST audit found and fixed a long-position RoPE discrepancy:
Python FP64 phase calculation disagreed with the official FP32 phase path near
64K. It also demonstrated that omitting FP4 index activation quantization changes
the selected sparse regions. Those QDQ operations are now in the native graph.

Exact equal-score TopK ties use a deterministic lower-index-first policy in STeP.
PyTorch's equal-score TopK index order is unspecified and can select different
regions. A dedicated test records this valid-but-output-changing tie case; strict
whole-layer comparisons use fixtures without ties at the selection boundary.

The GPU TileLang quantization and Sinkhorn kernels are not executed on this CPU
host: their equations are independently ported. This is separate from the pinned
Python methods, whose actual AST bodies execute unchanged. The native graph's
BlockQuantize operation returns dequantized FP32, deliberately excluding the
reference GPU kernel's final BF16 cast. Historical cache inputs are supplied at
the stored/dequantized boundary; newly produced cache entries are quantized in
the graph and emitted as explicit writes.

## Stage two: spatial implementation and current validation

`spatial_layer.py` composes all eight decoder variants with explicit chiplet
ownership, tensor-parallel projections and runtime-indexed expert weight shards
(EP=1), mHC and Engram. Attention head and sequence degrees are independent of
local interleaved chunk count. The current TP degree equals the grid size.
`spatial_index.py` performs streaming live index scoring and bounded score/ID
TopK, including candidate-region selection/reuse and the live compressed-key
update. It does not store a context-width selection mask or preselect indices
on the host. Exact-score ties select lower global IDs first.

The shared `deepseek_v4_pro/shared_latent.py` supplies single-read shared-latent
FlashDecode and predicated owner-local sparse reads. Index-query and cache QDQ
remain in the graph. Query forwarding and reductions use adjacent chiplets;
logical channel depth and the specified physical-link connection bound remain
20. Numerical route checks are not physical placement/capacity certification.

On the immutable unified v8 native backend, 58 sequential tests plus 28 bounded
index tests passed (73.87 seconds), and 13 complete spatial layer comparisons
passed (117.62 seconds). The final single-recurrence graph subsequently passed
the same 13 numerical and actual-request coverage cases in 80.66 seconds;
the final 86-test sequential/index regression passed in 67.28 seconds. These cover all eight variants, 1/4/8/64 chiplets,
C=1/2/8 and head/sequence degrees (2,2) and (4,1), on reduced tensor dimensions
with the released 384-expert/top6 router. Tests execute native numerical STeP;
these durations are host test runtime, not accelerator latency.

The index reservoir holds K score/ID pairs, one B-key block, H-by-B scores and
fixed query/head weights. Candidate filtering uses Kcandidate-by-B membership
storage, independent of context but potentially large. A 2K-versus-128K index
storage-inventory test checks invariant buffer/scan/channel signatures. No
physical PMU-fit or zero-spill claim is made from this logical inventory.

Window and selected compressed-cache streams now concatenate before one local
recurrence per chiplet, with a shared block width of one latent row. Sink and
current-token state are merged exactly once; normalization follows the global
merge. Request audits compare actual selected IDs with owner-reader requests,
and separately account for row-aligned physical transfers and padding.
Stage three still requires physical lowering of new numerical primitives,
capacity checks, hardware completion and measured traffic/timing.

To reproduce spatial numerical and request-coverage checks with the pinned native
build (its provenance lists shared primitive source hashes):

```sh
PYTHONPATH=/tmp/frontier-unified-stage2-20261020-v8:/Users/hossfeld/git/kunle/elasticy-chiplet/step_tl/src:/Users/hossfeld/git/kunle/elasticy-chiplet/step_tl/src/proto:/Users/hossfeld/git/kunle/elasticy-chiplet/step_tl \
 /tmp/chiplet-gather-venv/bin/python -m pytest -q \
 investigations/frontier-models-20261020/deepseek_v41_flash/test_spatial_index.py \
 investigations/frontier-models-20261020/deepseek_v41_flash/test_spatial_layer.py
```

Shared imports are `spatial_common.py`, `storage_audit.py`, and Pro's
`shared_latent.py`/`owner_reader.py`. Required native operations include bounded
MergeTopK (binary and Scan), TopKIdsToU64 with padding, ExtractRows,
TransposeTile, OwnerMask, owner-predicated random reads, UInt64 streamification,
and BlockQuantize. Source installation helpers are retained here; unified
backend provenance is authoritative for the tested combined native sources.
