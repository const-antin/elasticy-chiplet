# PMU throughput: reach II > 0.9 across supported configurations

This issue tracks the gap between the measured PMU throughput and the target `II > 0.9`. A reproducible rank-1 `PMUMaxPerformance.bsv` sweep now provides a shared baseline for investigating where cycles are spent and evaluating improvements.

The current baseline is below the target on both ports across the measured sweep. The goal is to reach the target consistently, with coverage for accumulation, repeat, and retile as well as the baseline mode. The attached measurements and retained traces should help us isolate the limiting behavior and verify progress against the same criteria.

In this issue, **II denotes throughput in data flits per cycle**:

```text
II = num_data_flits / (last_data_cycle - first_data_cycle)
```

Measure each port independently over its first-to-last data-flit window across the entire simulation, including gaps between chunks. Count only data-bearing flits. Write measurements use `VC Interconnect -> CU` deliveries to PMU `(4,9)`, data-input port `0`; read measurements use Printer outputs. Stop at the Printer end token.

The baseline uses Bufferize **rank 1**, 32 chunks of N tiles, `N = 1, 2, 4, …, 1024`, and `storage_limit = 2` and `20`. All 22 cases were run using the existing `b_sim` without rebuilding or relinking the system, with private instruction files for concurrent simulations. The plots use a log2 x-axis.

| Storage limit | Best write II | Best read II | Write II at N=1024 | Read II at N=1024 |
| --- | ---: | ---: | ---: | ---: |
| 2 | 0.481 | 0.424 | 0.395 | 0.346 |
| 20 | 0.852 | 0.425 | 0.562 | 0.292 |

Increasing the storage limit improves the measured write throughput; read throughput is similar at small chunk sizes and lower at larger sizes. Both sides show lower throughput toward the large end of the sweep. These observations give us starting points for investigating the limiting behavior; they do not yet identify a root cause.

**Storage limit 2 — write**

![Rank-1 write throughput, storage limit 2](storage_limit_2/save.png)

**Storage limit 2 — read**

![Rank-1 read throughput, storage limit 2](storage_limit_2/read.png)

**Storage limit 20 — write**

![Rank-1 write throughput, storage limit 20](storage_limit_20/save.png)

**Storage limit 20 — read**

![Rank-1 read throughput, storage limit 20](storage_limit_20/read.png)

All baseline cases have exactly `32 * N` data flits on each port. Counts, cycle endpoints, and throughput were independently checked against the retained raw logs, along with the decoded rank, storage limit, tensor shape, and private instruction snapshots. The 12 benchmark harness tests pass, and a single-point rerun reproduced the exact cycle endpoints. Accumulation, repeat, and retile performance are additional required coverage; these plots do not establish their performance.

The example, runner, measurements, and reproduction setup are on branch
`bug/pmu_performance`. Follow `membench.md` for fresh-checkout setup, including
the recorded source-baseline patch and existing simulator prerequisite. From
the prepared benchmark worktree:

```sh
python3 membench.py --output build/membench_new_results
python3 membench.py --storage-limit 20 --point 64 --output build/membench_new_results
python3 membench.py --plot-only
```

**Closing condition**

The issue is complete when **`II > 0.9` is reached for all configurations**, using the measurement above:

- [ ] Baseline: both write and read sides, for every chunk size `1, 2, 4, …, 1024` at storage limits `2` and `20`.
- [ ] Accumulation: `II > 0.9` on the **write side** for every supported accumulation configuration across the same sweep.
- [ ] Repeat: `II > 0.9` on the **read side** for every supported repeat configuration across the same sweep.
- [ ] Retile: `II > 0.9` on **both sides** for every supported retile configuration across the same sweep.
- [ ] Cover supported combinations of these modes, with the same targets on the applicable sides, and record the tested parameter matrix.
- [ ] Preserve functional correctness: validate output data and mode-specific expected flit counts, including repetition and retile effects.
- [ ] Attach updated plots and retain raw logs, cycle endpoints, and reproducible configurations for every case.

Completion requires a value strictly greater than `0.9` for each individual configuration, with the same first-to-last data-flit window. This gives us a consistent acceptance criterion across the full matrix.

<!-- Before posting: upload all four PNGs to GitHub and replace the relative image references above with their attachment URLs. -->
