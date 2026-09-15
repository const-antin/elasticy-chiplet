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

**Required conditions for closure — all must be satisfied**

This issue may be closed only after **all four performance requirements below
are demonstrated on the proposed fixing commit**, correctness is verified, and
the required benchmark evidence is included in the commit response described
below. Partial improvements can be recorded here while the issue remains open.

- [ ] **(a) This configuration:** the attached rank-1 baseline reaches **`II > 0.9` on both the store and read sides**.
- [ ] **(b) Accumulation:** reaches **`II > 0.9` on the store side**.
- [ ] **(c) Repeat:** reaches **`II > 0.9` on the read side**.
- [ ] **(d) Retile:** reaches **`II > 0.9` on both the store and read sides**.

Each requirement applies to **every chunk size `1, 2, 4, …, 1024` at both storage
limits `2` and `20`**, for every supported configuration of the relevant mode.
Include supported combinations of these modes and document the tested parameter
matrix. Each individual case must exceed `0.9`; a sweep average, a best-case
result, or exactly `0.9` does not meet the requirement. Keep the measurement
formula and first-to-last data-flit windows defined above unchanged.

- [ ] **Correctness:** validate output data and mode-specific expected flit counts, including accumulation, repetition, and retile effects.
- [ ] **Evidence:** include the complete benchmark results in the commit response, as specified below.

**Required results in the commit response**

The response accompanying the proposed fixing commit must include the actual
results from the attached `membench.py` script, run against that commit. Post
this response on the issue and identify the commit SHA so the evidence remains
available when reviewing closure. A statement that the issue is fixed, passing
unit tests, or a code change alone is insufficient to close it.

Include all of the following:

1. The fixing commit SHA, exact reproduction commands, simulator fingerprint,
   and mode parameters used. The simulator must reflect the proposed fix.
2. A results table **in the response itself** with mode/configuration, chunk
   size, storage limit, measured store/read II on the applicable sides, and
   pass/fail for every required case. Identify any missing or failing cases.
3. All generated store/read plots for the baseline and required modes, with
   results JSON/CSV attached or linked to files at the tested commit.
4. Retained raw logs, per-port data-flit counts and first/last cycle endpoints,
   and the outcome of output-correctness checks, sufficient to audit the results.
5. An explicit status for each closure item **(a)–(d)**, with links to its evidence.

The current script covers the baseline sweep. Extend its reproducible coverage
to accumulation, repeat, retile, and their supported combinations as part of
the fix, retaining the same metric and mode-specific correctness checks.
Baseline results alone do not establish that the other modes meet the target.

**If any required case fails, remains untested, or lacks the evidence above,
the issue remains open.** This includes after a partial fix is merged.

<!-- Before posting: upload all four PNGs to GitHub and replace the relative image references above with their attachment URLs. -->
