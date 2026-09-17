# PMU sharing in GRID_N=1 flash decode

This audit replays the saved batch-16 flash-decode workloads from
`elasticy/build/shuffle-flash` on their frozen four-bit, 4×4-chiplet DAM model.
Each chiplet contains three PMUs; the counters below concern the dedicated
PMU storage network within each chiplet, not normal inter-chiplet data traffic.

**None of the four saved flash-decode cases exercises PMU storage sharing.**
Across all 48 PMUs, every case records zero tiles sent to neighbors, zero tiles
hosted for neighbors, zero neighbor read-line events, and zero PMU off-chip tiles
written/read. All four exactly reproduce their baseline execution cycles,
global completion cycles, simulated cycles and chiplet-boundary transfer counts.

| Chunks | Execution cycles | PMU loads | Tiles sent/hosted | Neighbor read-line events | PMU off-chip tiles written/read |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 134,729 | 24,696 | 0 | 0 | 0 |
| 2 | 73,323 | 25,600 | 0 | 0 | 0 |
| 4 | 41,914 | 26,896 | 0 | 0 | 0 |
| 8 | 33,603 | 28,912 | 0 | 0 | 0 |

All copied input files remained unchanged. The counters establish that these
specific workloads use their owning PMUs without exercising the neighboring
storage path. They therefore provide no flash-decode coverage of that feature.
This is distinct from ordinary inter-chiplet traffic, which remains substantial.

## Positive control

The saved linear-to-blocked retile N=128, storage-limit=20 case exercises all
three PMUs on chiplet 9. Local PMU 2 sends 2,048 tiles to neighbors; PMU 1 hosts
1,992 and PMU 0 hosts 56. PMU 2 records 253 neighbor read-line events and 4,096
loads. No PMU off-chip traffic is recorded. Execution matches the original
11,775 cycles exactly, as do global completion, simulated cycles and boundary
transfer counts. See `retile-positive-control.json`.

## Observation and validation

`prepare_observer.py` copies the cached simulator, adds a host-side observer to
`mkDamNode.cxx`, recompiles only `mkDamNode.o`, and relinks. The other 26 object
files, including all PMU implementation and scheduling objects, are reused
byte-for-byte. The original cached model is unchanged. The observer reads
existing registers through the side-effect-free `MOD_Reg::METH_read()` method;
it does not change RTL, rule guards, scheduling, or simulated cycle accounting.
`observer.patch` and `observer-provenance.json` preserve the exact changes and
binary fingerprints.

Counter baselines are captured at the hardware start command, excluding reset
and initialization. Each subsequent cycle accumulates modulo-65536 deltas into
64-bit host totals, so 16-bit counter wraparound is accounted for. Counters are
not reset by PMU reconfiguration. Totals print at process exit and are indexed
by chiplet log and local PMU number. `neighbor_lines_read` counts line-ending
load responses at the requesting PMU; it is not a count of hosted tiles.

`summarize.py` requires all 48 PMU snapshots, equality of sent and hosted totals,
and exact baseline agreement for execution cycles, global completion cycle,
simulated cycles and chiplet-boundary transfers. Reports, input hashes, extracted
counter lines and full-log hashes are retained alongside this note. Raw replay
logs are under `/tmp/pmu-sharing-n1-c{C}-v2-run/`.

These replays retain the original mocked tensor read/write settings. They
establish storage-path usage and timing/control behavior, not numerical
attention correctness. A lack of sharing in these specific workloads does not
establish that other batches, shapes or placements never use it.

## Replay

With the observer model prepared and a Python environment containing the DAM
runtime dependencies, run from the repository root (local Unix sockets required):

```sh
PATH=/opt/bsc-2025.07-macos-15/bin:$PATH \
DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1 \
python3 elasticy/sim/dam/cli.py run \
  docs/validation/pmu-sharing-n1/c8-config.json --timeout-secs 1200
python3 docs/validation/pmu-sharing-n1/summarize.py 1 2 4 8
```

Use a fresh run directory when repeating an audit. The saved configurations
point to private copies of the original workload data under `/tmp`.
