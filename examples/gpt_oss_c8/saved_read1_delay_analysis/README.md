# Saved 128K C8 delay analysis

Measured run: `gpt_oss_neighbor_collectives_128k_c8_read1/hwsim/dam/run-_opmbtbf`.
BS=1, context 131072, HP8/SP8, C=8, TP64/EP1, 8×8 chiplets,
regular PMU, bounded KV streaming, feedback PMU and neighbor collectives.
Preserve 20 local connections per physical link. The hybrid router uses five
data VCs with depth two per VC, and control depth two; DAM boundary FIFO
depths are separate. Earlier depth-20 wording conflated connection bookkeeping
with data buffering.
Read-credit refill is one tile/cycle/chiplet; prepaid endpoint credits permit
instantaneous bursts, so this is not a hard per-cycle accepted-request cap.

## Measured result

- Execution: 32,626 cycles; preload: 8,516 cycles.
- Tensor reads: 1,048,701; aggregate average 32.1431 tiles/cycle,
  50.2236% of a 64-tile/cycle target.
- K/V reads: 524,288 tiles; first at execution cycle 7, last at 19,388.
- Address audit: no duplicate or missing required logical KV reads.
- Attention temporary storage spill/reload: zero.
- Simulation wall time: 3,595.36 seconds.

Every local engine reads 8,192 KV tiles. Engine 13 finishes its KV reads at
11,886; engine 3 at 19,388, a 7,502-cycle finish skew. Engine 3's last local
input data/End arrives at 19,766/19,768. The scan tail therefore contains
real late KV consumption; it is not solely a delayed terminal End token.
These are observations, not proof of the cause of engine skew.

The matched two-credit 128K run took 30,670 cycles with the same tensor traffic;
one credit increases total execution by 1,956 cycles (6.38%). This is a measured
bandwidth ablation. Recurrence, placement, scheduler, and congestion ablations
remain outstanding; do not present them as measured results.

Per-phase last unit-input data arrivals are 19,766 (local attention), 20,336
(global merge), 20,631 (sink/normalize), 24,115 (output projection/router),
31,890 (experts), 32,449 (residual). These are overlapping phase envelopes,
not an additive critical path, and include prefetch inputs. A long End gap on
a runtime expert-index stream does not establish that it gates the first FFN read.

Hardware payloads are synthetic and expert indices act as runtime triggers.
This run validates control, addresses, completion and timing, not numerical
accuracy or a physical HBM timing model. Numerical reference tests are separate.

## Reproduce analysis from the archived trace

`delay-analysis.tar.gz` contains raw logs, report, placement, manifest,
encoded instructions, generated configuration, analysis scripts and source patches.
`manifest.json` records SHA-256 and size of every archived input and the original
repository commits. Extract into a fresh directory; Python 3.11 with numpy and
matplotlib is sufficient for the analysis scripts:

```sh
tar -xzf delay-analysis.tar.gz -C /path/to/fresh-directory
cd /path/to/fresh-directory
python - <<'PY'
import hashlib, json
from pathlib import Path
for name, spec in json.loads(Path('manifest.json').read_text())['files'].items():
    h = hashlib.sha256()
    with open(name, 'rb') as f:
        for block in iter(lambda: f.read(1024*1024), b''):
            h.update(block)
    assert h.hexdigest() == spec['sha256'], name
print('All archived inputs verified')
PY
python scripts/analyze_gpt_oss_delays.py --out out --run run --output-dir out/analysis
python scripts/analyze_end_token_gaps.py --out out --run run --output out/analysis/end-token-gaps.json
python scripts/analyze_flashdecode_tail.py --out out --run run --output-dir out/analysis
python scripts/plot_gpt_oss_delays.py --output-dir out/analysis
```

The plot derives timings and phase count from the trace; no old run's constants
are embedded. Its credit curve reports allocated credits/cycle, not accepted-read
MBU. Use the separately saved `mbu-by-phase.png/json` for accepted-read MBU.

## Re-run hardware in the existing worktree

Requires the repository's Python/BSV/DAM dependencies and working toolchain.
Use the frozen, existing output directory to preserve the actual placement:

```sh
DAM_LOCAL_MEMORY_READ_TILES=1 python scripts/reproduce_gpt_oss_c8.py hardware \
  --out example/out/gpt_oss_neighbor_collectives_128k_c8_read1 \
  --context 131072 --bounded-streaming --pack-iters 160000 \
  --reduction-topology linear --neighbor-collectives \
  --owner-reservations '{"1":{"PMU":3,"IO":2,"MMU":2}}'
```

The trace archive is self-contained for analysis, not a standalone hardware SDK.
For fresh source generation use the same flags with `regenerate` and a fresh
output directory, followed by `encode` and `hardware`. Fresh placement is not
guaranteed identical across toolchains. Do not suspend live DAM workers.

## Refresh the snapshot

After analysis completes:

```sh
python scripts/freeze_gpt_oss_delay_analysis.py \
  --out example/out/gpt_oss_neighbor_collectives_128k_c8_read1 \
  --run example/out/gpt_oss_neighbor_collectives_128k_c8_read1/hwsim/dam/run-_opmbtbf \
  --destination examples/gpt_oss_c8/saved_read1_delay_analysis
```

This snapshot is local; nothing is pushed. Source patches capture tracked dirty
changes in the main and STeP repositories. Exact trace analysis does not require
reconstructing those repositories; all four standalone analyzer/plotter scripts
are included in the archive.

## Verified replay (2026-10-13)

All 107 archived files passed SHA-256 and size verification. In a fresh temporary
directory, the three raw-trace analyzers reproduced `c8-delay-analysis.json`,
`end-token-gaps.json`, and `engine-tail.json` with exactly equal parsed JSON.
The plotter also completed with Python 3.11, numpy, and matplotlib.

A convenience helper verifies the archive and runs those four steps without
launching hardware (choose a destination that does not already exist):

```sh
python examples/gpt_oss_c8/saved_read1_delay_analysis/replay.py /tmp/my-delay-replay
```

Allow roughly 3 GB of free space for extraction. See `replay-verification.json`
for the archive digest and checks. This helper and verification record supplement
the original frozen archive; they do not change its measured inputs.

## Later mask-storage finding

The 8×8 trace remains an exact measured replay. Subsequent 4×4 runs exposed
a context-sized compiler-generated mask buffer and failed the zero-spill audit.
Zero spill in this archived 8×8 run is not evidence that all temporary storage
is context-independent. See ../saved_mask_streaming_correction. Its compiler
fix has passed lowering tests; corrected hardware measurements remain pending.
