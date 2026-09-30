# Passthrough neighbor page-boundary reproducer

This reproduces issue #96 on `b74518b4` and main `766cd177`.
It uses two PMUs, holds the output to force neighbor storage, and supplies
4,096 ordered tiles with a logical stop every four tiles. Physical pages hold
eight tiles. Releasing output backpressure must preserve all payloads, stop
tokens, and the single final End; no reference stream is expected.

Build from the repository root:

```sh
make -C elasticy TOPFILE=test/PMUPassthroughNeighborBoundaryTest.bsv \
  TOPMODULE=mkPMUPassthroughNeighborBoundaryTest \
  BUILD_ROOT=/tmp/pmu-passthrough-neighbor \
  'BSC_DEFS=-D SIM_SCALAR_BITS=1' NPROC=2 \
  'BSC_LINK_FLAGS=-parallel-sim-link 2 -Xc++ -O0' b_compile b_link
/tmp/pmu-passthrough-neighbor/bin/mkPMUPassthroughNeighborBoundaryTest_b_sim
```

On macOS, the build was run with
`CXX=/opt/homebrew/opt/llvm/bin/clang++`.

Observed baseline output (simulation takes about 0.2 seconds after building):

```text
REMOTE_EOS vp=0 idx=2 st=1
REMOTE_EOS vp=0 idx=6 st=1
duplicate neighbor eviction membership
```

The initial tile bypasses memory, so the first logical stop occupies frame 2.
Both EOS stores target the same page. `phase7_store` suppresses logical chunk
closure locally under passthrough (`emit_now`), but its remote `msgStore` uses
`se.emit` directly. The host treats each EOS as a completed page and attempts
to register it twice. This also exposes an incomplete page to eviction.

Do not suppress the membership assertion. A fix must make remote completion
consistent with passthrough storage semantics and preserve payloads, stop
levels, backpressure, and final End. Bluesim can exit zero on `$fatal`; a
successful regression requires the explicit PASS line and no failure text.

This is separate from the full attention assertion: the frozen attention
configuration contains no passthrough PMUs. No attention root-cause or
performance claim follows from this reproducer.

## Fixed behavior and additional cases

Logical stops preserve their payload metadata but do not send remote EOS.
The trailing End sends `NocClose` on the same ordered NoC channel as stores.
The host patches the final link through the VP mapping and inserts only a
previously incomplete page into its eviction list. Full pages are already
complete and must not be inserted again, including after migration off-chip.

The default case spans local, neighbor and off-chip storage. `+partial` ends
at neighbor frame 2 (1,100 tiles), and `+full` ends at neighbor frame 7
(1,105 tiles). Add `+outstanding` to drain before End, allowing a remote read
to park on the final pending link. Both must resume and emit exactly one End.

`+evict_tail` fills the neighbor
with higher-priority local data before End, forcing the completed hosted
pages off-chip; closing and reading the migrated tail must also succeed.

Run all six variants, the capacity regression, and the existing three
release-trigger cases with:

```sh
python3 elasticy/test/run_pmu_end_regressions.py --build-root /tmp/pmu-end-regressions
```

`PMUReleaseOnEndCapacityTest` sends 32 streams of lengths 7, 8, 9 and 24,
with immediate and delayed End for each length. After checking every payload,
stop and End, it lends all on-chip pages to a client. Main drains all streams
but loses pages; the fixed implementation must make all 128 pages available.
An unused next-page cursor (`idx == 0`) remains owned by the allocator when
End closes the prior stream. Only a cursor into a partially filled page is
retired. An empty slot is left untouched so a same-cycle allocation or remote
grant cannot be overwritten.

## Focused validation

The focused checks pass 21/21, including the six passthrough cases above,
release triggers and capacity, the #84 allocation race, parallel token order,
remote accumulation, early and late remote links, page regrants, and rank 2/3/4
section readiness. The unmodified `766cd177` baseline returns only 112 of
128 pages in the capacity test; the fixed version returns all 128.

The machine-readable results and compressed logs are in
[`results/pmu-end-close/focused.json`](results/pmu-end-close/focused.json).
Recorded source hashes identify the production code and new regressions
used for these checks. Performance validation is recorded separately; these
focused checks alone do not establish unchanged system throughput.

The [landing validation record](results/pmu-end-close/validation-at-landing.json)
records the completed performance comparisons at integration. All 57 shuffle
cases match the saved baseline exactly. The full throughput, cross-node and
flash-decode validation was still in progress at that point; the record does
not claim a completed performance sign-off.
