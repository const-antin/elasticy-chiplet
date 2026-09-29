# PMU link update reaches an unmapped virtual page

The complete serial Llama3-8B layer replay aborted at cycle **1,143,996**:

```
PMU[0,1] apply_link_update: unmapped VP 39
Error: chiplet 0: ... after cycle Some(1143996) ... failed to fill whole buffer
```

The workload passed numerical STeP output/full-KV checks, strict lowered dataflow,
placement and instruction encoding. The hardware process failed; there is no
completed hardware latency or roofline result. The cause is under investigation.
`failure-tail.txt` preserves the observed error, and `manifest.json` records identity.

## Reproduce the observed hardware workload

Initialize `elasticy/bsc-contrib`; provide Bluespec (`BSC`), C++ (`CXX`), Python 3.10+
and Cargo, as described in `elasticy/sim/dam/README.md`. From the repository root:

```sh
git submodule update --init elasticy/bsc-contrib
python3 investigations/pmu-unmapped-link/reproduce.py --output /tmp/pmu-link-repro
```

The directory must not exist. `--prepare-only` validates and extracts the inputs
without building or simulating. Six hardware classes are built on first use;
full replay can take hours. `DAM_BUILD_JOBS=1` limits concurrent native builds.

The fixture contains the **exact 144 encoded instructions and 17 hex data files**
from the failing run, with per-file SHA-256 validation. No Python model packages,
external weights, absolute original paths, or instruction regeneration are needed.
`PackedConfigs.bsv` is included for inspection. Tensor payloads are mocked; metadata,
stream ordering, routes, memory allocation, spill and credit timing remain active.
This reproduces hardware control/memory behavior, not numerical arithmetic.

The observed run used `b78762fe`; all PMU/SCU BSV sources are unchanged at the
requested `integrate/main-new-models` base `6883a2cf`. The integration branch has
additional Scan lowering/schema differences, which do not rewrite this already
encoded fixture. Hybrid transport, one-bit scalars, host optimization 1, the
4x4-cut monolithic fabric, and read2/write1/period1 are explicit in the script.
The exact-cycle failure has been observed once; a second complete replay is not
claimed. The smaller-tile candidate running separately is not this reproduction.

Expected correct behavior: all 16 partitions complete and drain, with no PMU
mapping fatal. Do not suppress the fatal or count process exit zero alone as pass.

## Focused hosted-page lifetime reproduction

The public release/regrant test exhausts all 128 physical pages with two-frame
terminated chains, returns one lease, and fills its replacement with a longer
chain. Its final payload is delayed while a reader is active. On the unchanged
integration PMU, both ordinary and bounded three-frame reads fail with:

```
HOSTED_POOL allocated=128 denials=0 returning_vp=0
REGRANTED vp=0
FAIL stale terminal on an open remote frame, count=1 final_stored=0
```

A bounded singleton request issued before its non-EOS payload arrives times out
with zero replies. These are observed failures, not just assertions inferred
from source. Run all three scenarios from the repository root:

```sh
python3 elasticy/test/run_pmu_remote_regrant.py --build-root /tmp/pmu-regrant
```

The runner requires `bsc` on PATH and checks explicit pass/failure messages,
because Bluesim can exit zero after `$fatal`. It writes a build log and one log
per scenario. `--binary` can exercise an existing build without recompilation.
The tests validate payloads, stop/end-rank metadata, successor locations, and
that the final response follows its payload store.

At reproduction commit `a987ace2`, remote nonterminal stores leave their own interior `NextKind`
untouched, allowing a prior lease's `NEXT_NONE` to survive. Resetting that state
also requires bounded reads to distinguish a committed payload from an
unwritten frame; otherwise partial release-on-End pages can stall.

This focused failure establishes a metadata lifetime defect. It does not by
itself establish the cause of VP 39 in the full-layer replay. A diagnostic that
released the lease after the premature terminal timed out rather than producing
the mapping fatal; automatic VP reuse is a possible explanation, not a proven
trace of the original failure. Full-layer completion remains required.

## Candidate fix validation

The candidate writes fresh `NEXT_NONE`/`NEXT_PENDING` with every remote payload,
tracks the current lease's committed frame frontier, and retains the complete-page
gate for `NEXT_SET`. Final bounded reads may complete after their payload commits
without requiring a successor. It does not suppress invalid-mapping assertions.

Eight scalar-1 Bluesim scenarios passed on the candidate:

- All three release/regrant scenarios above (each observed failing on the base).
- `mkPMURemoteLinkCommitTest`: early and delayed `NEXT_SET`, full non-EOS page,
  reader backpressure, exact payload/metadata/successor checks.
- Existing `mkPMUAccumRemoteTest +links +epochs +metadata`: 3,456 tiles, three
  End tokens, 3,072 remote updates/acks/reads; 61,233 cycles.
- Existing `mkPMUAccumRemoteTest +peer_evict +metadata +credits`: 1,152 tiles,
  one End, 1,024 remote updates/acks/reads; 69,469 cycles. The test requires
  actual owner off-chip traffic and throttles credits.
- Existing `mkPMUAccumRemoteTest +ragged +fillonly +metadata`: 13 tiles, one
  End, 13 remote reads; 2,510 cycles.

For either additional top module, build from `elasticy/` with the matching
`TOPFILE` (`test/SMU/PMURemoteLinkCommitTest.bsv` or
`test/PMUAccumRemoteTest.bsv`):

```sh
make TOPFILE=test/SMU/PMURemoteLinkCommitTest.bsv TOPMODULE=mkPMURemoteLinkCommitTest \
  BUILD_ROOT=/tmp/pmu-links BSC_DEFS='-D SIM_SCALAR_BITS=1' NPROC=1 \
  BSC_LINK_FLAGS='-parallel-sim-link 1 -Xc++ -O0' b_compile b_link
/tmp/pmu-links/bin/mkPMURemoteLinkCommitTest_b_sim
/tmp/pmu-links/bin/mkPMURemoteLinkCommitTest_b_sim +late_link
```

Require explicit PASS output and reject FAIL/TIMEOUT output even on exit zero.
These local tests establish the metadata fix and adjacent behavior, not complete
Llama3 hardware latency or roofline utilization. Full-layer replay remains pending.
