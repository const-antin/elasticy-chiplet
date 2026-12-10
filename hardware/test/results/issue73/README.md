# Local off-chip accumulation qualification

This archive accompanies [the implementation note](../../../docs/pmu-virtual-accumulation.md).
The matched baseline is main `dfe3ed805b1fe79a17b05bc5ab35bceab91bebf3`.
The reproduction is the isolated two-PMU fixture from issue #73, strengthened to
check payloads, physical/logical stops, and End boundaries. The original full
decode-layer run has not been replayed.

- `validation.json` records focused cases and their outcomes.
- `provenance.json` records full-model, driver, harness, and PMU source hashes.
  Only `src/SMU/BSV_PMU.bsv` differs between matched hardware sources.
- `driver-comparison.json` verifies identical normalized Rust sources,
  toolchains, and build flags. The drivers were built in separate worktrees
  and their binary hashes differ.
- `throughput-comparison.csv` records all 120 checked throughput points;
  `throughput-comparison.json` records the only timing changes, the two improved
  1,024-tile grouped-accumulation points. The other 118 points are identical.
- `startup-retry.json` preserves one pre-simulation Unix-socket collision and
  its successful exact rerun. The initial sweep completed 119 points; the
  unchanged rerun completes the 120-point qualification.
- `shuffle-comparison.json` compares all 57 full-fabric shuffle results,
  including timing; every result is identical to main.
- `group1024-replay.json` records the full-fabric repeated-capacity replay:
  32,768 input tiles, 8,192 checked outputs, and one End. Input throughput is
  0.996594 tiles/cycle, versus 0.995111 on main; output finishes 49 cycles earlier.

Validation uses `SIM_SCALAR_BITS=4` and BSC 2025.07. It checks addressing,
arithmetic through the existing scalar operator, metadata, progress, and
throughput; it does not establish BF16 numerical accuracy.

Reproduce the focused suites from the repository root with:

```sh
python3 elasticy/test/run_pmu_virtual_accum.py --suite host --output /tmp/pmu-host
python3 elasticy/test/run_pmu_virtual_accum.py --suite wide --output /tmp/pmu-wide
python3 elasticy/test/run_pmu_small_accum.py --output /tmp/pmu-small
python3 elasticy/test/run_pmu_accum_retention.py --output /tmp/pmu-retention
```

The full suites use:

```sh
python3 elasticy/test/run_throughput_sweep.py --output /tmp/pmu-throughput --work /tmp/pmu-throughput-work --jobs 3
python3 elasticy/test/run_dam_shuffle.py --output /tmp/pmu-shuffle --work /tmp/pmu-shuffle-work --jobs 3
```

Milestone 3 passes all 120 throughput points and all 57 shuffle cases.
Neighbor-owned updates, parallel virtual traversal, and further pipelining
remain milestones 4–6; this report makes no completion claim for them.
