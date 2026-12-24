# Decode padding masks (issue #3)

Work is based on main `517a559bf27e2a8f7701c3c75a35a158ad1a1932`.
The original shared checkout is untouched; development is in the isolated
`fix/issue-3-masking` worktree.

## Previous attempts

The archived implementations are still in [`mask_wip/`](../mask_wip/README.md),
including counter/MaskCol and partition/reassembly approaches. The historical
handoff is available with `git show 4d4b0a67:MASK_HANDOFF_3.md`. That commit is
explicitly titled "the ragged-padding mask does NOT work" and retracts prior
claims based on stale fabric binaries and misidentified ablations. Its passing
claims are not validation evidence for this change. The current build uses the
DAM source/toolchain identity checks and per-run completion reports.

## Mask and chunk semantics

The current FlashDecode path loads a row of additive score bias: zero for
valid tokens, negative infinity for padding. Valid counts include the newly
appended token and must be positive. The row order is request, KV head,
sequence tile, matching the head-separated cache reader. No new hardware
opcode or mask counter is required.

The real KV tile count determines cache reads, append location, and cache
writeback. Separately, the scan extent is rounded up to a multiple of C.
Missing score and value tiles are generated on chip; their scores receive
negative infinity. Chunking retains C independent round-robin recurrences.
The Rust functional simulator now models those independent states and keeps
all C finals instead of rejecting C>1 or treating it as an unchunked scan.

For finite valid scores, an invalid score contributes exp(-infinity)=0 to
both the numerator and denominator. A positive valid count guarantees a
nonempty final denominator. Each chunk retains (m, l, o). Merge computes
M=max(m), weights exp(m-M), and sum(weight*o)/sum(weight*l).
Empty chunks have l=o=0 and contribute zero. This uses the existing finite
running-max initializer; as with ordinary floating-point softmax, extreme
values outside the supported numerical range are not a real-arithmetic
proof. Tests compare against an independent fp64 softmax and exercise
large positive/negative scores and entirely empty chunks.

The stable merge needs buffers on all three chunk-final streams to break
bounded-channel reconvergence cycles. It is more expensive than the prior
unshifted exp(m) merge, which underflows for sufficiently negative scores.

## Regressions covered

`tests/test_masked_flash_decode.py` covers C=1,2,3,4,8,16, dirty cache padding,
partial and aligned final tiles, cache writeback position, independent scan
prefixes/prior states/finals, empty chunks, negative scores, tile widths 16/32,
head dimensions 16/128, and complete Qwen layer arithmetic with C=1,2,4,8,16.
`tests/test_qwen_inner_weights.py` covers the existing full-layer paths.

Rust dataflow tests cover bounded token loops, low-rank merge buffers, and
ragged padding. `elasticy/test/TiledReshapePaddingTest.bsv` checks actual
Bluespec output payloads, stop tokens, End retirement, and backpressure for
one-tile, partial, and multi-chunk groups at C=2,4,16. The former origin fast path skipped
padding when a real terminal tile occupied the origin.

The functional arithmetic oracle is Rust step-perf executing the serialized
STeP graph. hwsim and the DAM fabric use mocked tensor ALUs; their results
establish control/dataflow completion, not numerical hardware equivalence.
A passing numerical oracle or packing result alone does not establish that
hardware deadlocks are solved.

## Reproduction

Use the pinned step_tl and step-perf sources with the rebuilt step-perf Python
extension. In the isolated worktree the extension is in `.local-python`:

```sh
export PYTHONPATH="$PWD/.local-python"
export DAM_BUILD_JOBS=4
python -m pytest tests/test_masked_flash_decode.py tests/test_qwen_inner_weights.py -q
cargo test --offline --manifest-path hwsim/Cargo.toml --lib hwsim_df::buffer::
cargo test --offline --manifest-path hwsim/Cargo.toml --lib reshape_pads_ragged
```

The following runs document the earlier Scan cascade. The current Reduce
path receives the logical block count and ignores the former
`ELASTICY_FLASH_DECODE_CHUNKS` setting. See [the Reduce benchmark](flashdecode-reduce-spec.md#verification)
to reproduce the current masked graph.

The standalone attention fixture loads Q/K/V in an input stage, then keeps
cache access, online softmax, chunk merge, and output in one streaming stage.
This mirrors the full layer's on-chip Q/K/V stage boundary and avoids adding
three artificial I/O readers to the attention stage.

```sh
ELASTICY_FLASH_DECODE_CHUNKS=2 HWSIM_PLACER_SEED=3 HWSIM_ANNEAL_ITERS=10000 \
  python scripts/run_flow.py masked_flash_decode -cdp \
  --out-dir example/out/masked_flash_decode_c2 \
  --design "$PWD/designs/monolithic-n4-4x4.json" \
  --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1

ELASTICY_FLASH_DECODE_CHUNKS=2 HWSIM_PACK_ITERS=200000 \
  HWSIM_PLACER_SEED=3 HWSIM_ANNEAL_ITERS=10000 \
  python scripts/run_flow.py dynamic_combined_elasticy_fa_chunked -cdp \
  --out-dir example/out/full_masked_decode_c2 \
  --design "$PWD/designs/monolithic-n4-4x4.json" \
  --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --dfsim-timeout-secs 120
```

Run `-e` against each same output directory with `--elasticy-backend dam`.
For fabric control validation, set `DAM_MOCK_TENSOR_READS=1` and
`DAM_MOCK_TENSOR_WRITES=1`. The current tensor sidecars are dense scalar
placeholders, not address-indexed hardware memory images. These supported
switches retain real metadata reads and memory requests while mocking tensor
payloads; this run does not establish hardware numerical correctness.
Do not run encoders concurrently: they share `elasticy/instructions.hex`.
Do not change hardware sources during a model build: its final source-identity
check rejects mixed builds. Serialize compiler jobs because Symbolica permits
only one unlicensed instance. The sandbox also restricts Symbolica's local IPC.

## Validated results

All 55 numerical cases pass: the original 49, four C3 cases, and two additional
full-layer C1/C8 cases. Full-layer arithmetic is checked at C=1,2,4,8,16.
All five full-layer graphs and the standalone graphs pass dataflow, packing,
placement, Bluespec compilation, and fabric completion on the existing
`monolithic-n4-4x4` design. No larger fabric or phase-capacity bypass is used.

| Chunks | Full-layer fabric execution cycles | Standalone fabric execution cycles | Full-layer run | Standalone run |
| --- | ---: | ---: | --- | --- |
| 1 | 289503 | 1771 | `run-1y4yxs44` | `run-gwj_qm84` |
| 2 | 136919 | 1993 | `run-01yru4x_` | `run-7y5vs5vu` |
| 4 | 73873 | 2750 | `run-rf8rcz8f` | `run-rvc6wkkj` |
| 8 | 52785 | 3972 | `run-fzfc_76r` | `run-zzqr8uqm` |
| 16 | 66221 | 6424 | `run-2v6b1876` | `run-vtt27388` |

Standalone C3 also passes: `run-3912mxm2`, 2446 execution cycles. This extra
case checks that chunk padding and counters do not depend on powers of two.
Run reports live under `example/out/{full_masked_decode,masked_flash_decode}_cC/hwsim/dam/RUN/`.
Each report was checked for all 16 nodes done, balanced sent/received counts,
zero pending polls, and at least 20 quiet cycles after global completion.
The actual output traces contain exactly 16 final writes for each full layer
and six for each standalone case, followed by one End. Standalone output
stops are exactly `[2,3,2,3,2,5]`, preserving all request/head boundaries.

The six rebuilt hardware models have source keys beginning with
`825d0016a6ff`, `721463c29030`, `a20820e12ee1`, `f479fc335e84`,
`795a156315d3`, and `351d5abc05bd`. All runs above use these fixed models.

The full-layer dataflow simulations terminate every operator with zero trace
errors: C1 uses 343 operators and C>1 uses 386. Their cycle counts are 64701,
70197, 75129, 83904, and 86093, respectively. Dataflow cycles are a different
model from fabric cycles and are not interchangeable performance estimates.
Twenty packed-codegen tests pass (one unrelated test is ignored), and all five
PMU internal-port/packing tests pass. Directed Bluespec padding tests pass at
C2/C4/C16, as does the full-grid/no-padding regression. The handshake
reconfiguration regression passes with the fix and fails on isolated original
main sources, with a nonzero process exit status.

## Hardware and lowering defects exposed by masking

- Real terminal data at a reshape origin incorrectly skipped padding. Both
  UnifiedMeta's active GridChunk controller and legacy TiledReshape are fixed.
  Original main fails the new C2 test at output zero, emitting st=4 instead
  of st=2. The original standalone fabric failure had 12 score tiles versus
  16 mask tiles; adding buffers could not fix that mismatch.
- Generic accumulation lowering silently mapped Max onto an add-only PMU.
  Chunk merge Max now stays on a CU, with its constant initializer preserved
  and its physical tile axes restored. A directed lowering/codegen test checks
  those properties. Multi-physical-tile Max remains explicitly unsupported.
- Hardware passthrough preserves stop tokens, but its frontend Streamify adds
  a singleton axis. Lowering now materializes that axis before the following
  Flatten. Previously adjacent heads collapsed into three outputs instead
  of six. Prepack simulation now models the actual metadata-preserving FIFO.
- A singleton RepeatStatic left on the inactive passthrough reference loop
  never received an End. Lowering removes that unused operator before packing.
  The simulator rejects unsupported external passthrough reference wiring.
- Passthrough ports enable unsolicited ingress. If an ordinary handshake also
  arrived, End previously left the input Active, permanently blocking the
  next configuration, which requires Idle. End now retires that handshake
  while unsolicited ingress remains enabled. This caused the full C2 stall
  at cycle 136992 in `run-43k2gzuu`; the same graph now finishes. The directed
  test checks reconfiguration and unsolicited data after End.
- The Rust dataflow PMU simulator could fill a bounded reference channel whose
  receiver was the same context. Sending one reference before servicing the
  receive side fixes that simulator-only deadlock.

These are reproduced defects in the current path. They do not establish the
exact cause of every archived masking attempt. This implementation validates
additive padding masks for decode; the separate legacy CausalMask opcode is
unchanged and is not exercised by this path.

## Performance interpretation

Chunking remains active: on the full-layer fixture, C8 takes about 5.5 times
fewer simulated execution cycles than C1. The tiny standalone ragged fixture
gets slower with larger C because extra padded chunks outweigh latency hiding.
These are control-simulation measurements with mocked tensor ALUs, not a
production throughput claim. Masking adds a score-bias read and add; stable
chunk merging also needs three final-stream buffers. Net masking overhead
against otherwise equivalent unmasked decode has not been benchmarked.
