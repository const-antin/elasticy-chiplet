# Llama3-8B: asynchronous IO-PMU, completed R6

The real Bluespec IO group contains IO engine → existing PMU → Meta1 → Meta2 → Meta3. Load descriptors and PMU input advance independently of the old output/Meta context. Prefetch remains inside the IO group and can run multiple configurations ahead, subject to the existing SRAM capacity and read credits.

The full placed 16-chiplet run passed the four-state audit for **all 240 IO units across all 62,882 execution cycles**: **15,091,680 unit-cycles, zero unexplained**. Address sequences, output counts, End, global idle and the quiet-fabric suffix passed. All 13 collected result files independently matched remote SHA256 hashes and byte counts.

## Measured result

| Measurement | R6 |
|---|---:|
| Start after programming → final output End | 62,882 cycles |
| Global start / final End | 4,218 / 67,100 |
| Start → global idle | 63,023 cycles |
| Primary read tiles | 922,528 |
| Read-admission MBU, 1 tile/chiplet/cycle | 91.6923761967% |
| Maximum primary reads per chiplet per cycle | 1 |
| Payload spill / reload tiles | 0 / 0 |
| Worker elapsed wall time | 4,751.502235 s |
| Simulator-reported wall time | 4,751.219491602 s |
| Physical PMU counter records checked | 2,320 |
| Input readers / output writers / final writers | 355 / 48 / 32 |

Scope: one Llama3-8B layer, BS1, context8192, 16 chiplets, grid_n=5, local hop1 and package hop10, one read and one write credit per chiplet/cycle, 64 configured DAM workers, 96 real native Bluespec models. Mock tensor IO retains real metadata and operator/PMU control. This measures read admission, not DRAM-bus occupancy or numerical accuracy.

R4 used the same 922,528 reads and completed in 62,263 cycles at 92.6039541943%. R6 is **619 cycles (0.9942%) slower**, with MBU lower by **0.9116 percentage points**. R4 had 32,534 unexplained IO-unit cycles across 20 units; R6 has none. Removing the prefetch blocker did not produce a speedup.

## Every remaining read-slot gap is accounted for

| State | IO-unit cycles | Chiplet read slots |
|---|---:|---:|
| Loading | 922,528 | 922,528 |
| No usable read credit | 3,341,183 | 1,017 |
| No further reads to issue | 9,913,953 | 39,444 |
| PMU demonstrably full | 914,016 | 43,123 |
| Unexplained | 0 | 0 |

The two columns have different denominators: 240 physical IO units versus 16 shared chiplet read slots. A unit can lack credit while another unit on that chiplet is loading. “No further reads” means all planned requests were issued and no descriptor remains pending; outstanding responses and stores can still drain. Final completion checks cover that drain.

The wide middle gaps are full-buffer backpressure; output/Meta consumers must retire old data to release SRAM. The final tail includes chiplets whose reads are finished while the layer still completes. Thus the invariant does not imply 100% end-to-end MBU.

## What changed and why the old reader could stop

Empty append and speculative pages were held by the linked PMU allocator even when they contained no live data. They could deny FIFO prefetch the final free frames. R6 yields those empty reservations under FIFO pressure, reacquires storage on actual linked write demand, and protects live, hosted and in-flight page leases. Fixed warm-up pools are disabled only for IO-group PMUs. Ordinary/MMU PMUs retain their policy.

In the original chiplet13/node78 witness, R4 stopped at 1,008 occupied frames during a 2,072-cycle interval. R6 fills all 1,024 frames in that interval and reports proven-full backpressure. The old output context still owns its output path until retirement.

Every physical PMU off-chip tile now consumes its own credit, including neighbor/parallel continuation tiles. A parked operation retains an unused credit; after a physical read it must obtain another.

Native tests passed 18 cases, including five future configurations before old output can start. The 320-tile variant fits; in the 1,280-tile variant four 256-tile contexts fill the 1,024-frame SRAM and the fifth waits for freed capacity. Matching and differing phases preserve payloads, Stops and Ends with zero spill/reload. The existing 256-slot IO response window and four-tile PMU response pipeline remain; no new large payload FIFO or larger PMU SRAM was added.

The first 32,768 cycles place all 9,904 fewer reads versus R4 in MLP Gate/Up. Several old output/Meta contexts retire later; chiplet7's residual-norm context ends 626 cycles later. This identifies a downstream delay, but does not establish whether its deeper cause is input starvation or output backpressure. No stronger causal claim is made.

## Artifacts and reproduction

- [Aggregate phase MBU](aggregate-and-reloads.png), also [PDF](aggregate-and-reloads.pdf).
- [All chiplets: phases and gap causes](phase-and-gaps.png), also [PDF](phase-and-gaps.pdf).
- [Metrics](metrics.json), [per-chiplet table](per-chiplet.csv), [state accounting](state-accounting.csv).
- Raw collected audits are in `terminal-audit/`; `gaps.json.gz` decompresses to the exact remote SHA256 in `collection.json`.
- `trace-contract.json` records original phase IDs and expected IO-unit/read descriptors.
- `launch-preflight.json` records program, source, driver, clock and model hashes; `hop10/config.json` and reports preserve the actual composition.
- `hardware.patch` and `source-integration.json` preserve the three-file implementation and native source-identity checks. The tested R6 hardware sources, regression runners and this result bundle are included in the R6 commit; R4 commit `654dac9774d79ecb1c57c54434bbe06f24bc1a68` remains the prior checkpoint.
- Native fixtures/runners are in the project: `scripts/run_io_pmu_demand_policy.py`, `scripts/run_io_pmu_five_ahead.py`, and `scripts/run_io_pmu_five_ahead_capacity.py`. Qualification logs are included under `native-qualification/`, `r6-five-ahead/` and `r6-five-ahead-capacity/`; `source-integration.json` and `capacity-native-replay.json` record the integrated-source checks.

To verify the collected audits and regenerate plots into a new directory, use:

```sh
python3 scripts/reproduce_plots.py --output /tmp/llama-r6-reproduced-plots
```

Requires NumPy and Matplotlib; the original environment is `/tmp/llama-async-plot-venv/bin/python`. This command reuses measured data and never launches simulation. Full-run launch/audit sources are retained here and in the immutable Lagos root `/home/hossfeld/.cache/elasticy/llama-async-20261127-v3/tile-credit-hardware-v6`; retained native models and raw 96-model logs remain there. A new simulation must use a separate output directory and revalidate the recorded manifests; do not rerun the terminal launcher into its completed directory.

Limit: the combined audit proves pool totals and per-PMU credit balances, not a general cycle-by-cycle admission proof for simultaneous primary reads and reloads. This run has zero physical PMU reload/accumulation reads and never exceeds one primary read per chiplet/cycle. PMU-only reload requests still use phase255 fallback; this zero-reload run does not validate original-phase ordering for that path. Static IO reader phase priority remains enabled. These limits do not change the measured four-state coverage.

## Checkout verification

From the repository root, no simulation or external artifact directory is needed for these checks:

```sh
python3 docs/results/llama16-async-io-r6/scripts/reproduce_plots.py --verify-only --output /tmp/llama-r6-plots
python3 scripts/run_io_pmu_demand_policy.py --audit-qualification docs/results/llama16-async-io-r6/native-qualification
python3 scripts/run_io_pmu_five_ahead_capacity.py --audit-run docs/results/llama16-async-io-r6/r6-five-ahead-capacity
python3 -m unittest discover -s docs/results/llama16-async-io-r6/scripts -p 'test_*.py'
```

To render the measured plots, omit `--verify-only` in the first command and use a fresh output directory with NumPy and Matplotlib installed. Component simulations can be rebuilt with the native runners in `scripts/` and the project Bluespec toolchain.

The original full-layer launcher is archived as provenance, not a portable one-command rebuild: it references the retained Lagos native models and program paths. This commit makes the R6 hardware, component tests, measured audit data and plot reproduction available from a checkout. The original raw 96-model logs and built model binaries remain on Lagos; this bundle does not embed them.
