# BW1 memory bandwidth timelines

Three original latency-1 bandwidth-series runs, matching the scaling plots:

| Grid | Execution cycles | Accepted read requests | Mean utilization |
|---|---:|---:|---:|
| 2×2 | 271278 | 1021981 | 94.1821% |
| 4×4 | 91444 | 1048177 | 71.6406% |
| 8×8 | 32698 | 1048897 | 50.1224% |

BS1, ISL131072, one full-attention GPT-OSS layer. Local memory is one read credit/cycle/chiplet; inter-chiplet side bandwidth is one tile/cycle; hop latency is one cycle. Synthetic-payload regular-PMU BSV timing, not numerical BF16 execution.

The JSON files contain 256-cycle binned accepted external read requests, colored by the reader's owning phase. Prefetch may precede computation; these are not compute-occupancy traces. Includes metadata and padding, excludes writes, configuration, and the quiet completion tail. Final partial bins use their actual width. Short prepaid-credit bursts can exceed 100% slightly. All panels use the same utilization scale but different time spans.

Recreate the diagrams from committed data with Python, numpy and matplotlib:

```sh
python scripts/plot_grid_mbu_timelines.py --data-dir examples/gpt_oss_c8/bw1_mbu_timelines
```

To re-extract from a replay's full logs, first generate the independent total-read audit, then extract bins:

```sh
python scripts/extract_full_run_mbu.py --point POINT
python scripts/extract_phase_read_timeline.py --point POINT --output TIMELINE.json
```

Use demand-shared BW1 results for grids 2 and 8 and scheduler-fixed BW1 results for grid 4. Exact original point paths and run IDs are in each JSON. Original logs are on Lagos under `/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013`; replay instructions and frozen workloads are in the adjacent `saved_demand_neighbor_sweep` archive.

Extraction verifies successful output completion, execution-cycle agreement, total-read agreement with the independent audit, 524288 KV tiles per run, and zero attention-temporary spill/reload. The plotter additionally checks all three expected cycles and read totals against the published sweep. No new simulations were needed.
