# Full five-VC FlashDecode run and cycle-level roofline

The saved .9375 configuration **completes successfully**. This run removes the 18,000-cycle measurement cutoff and lets the program reach global completion and quiet drain. Hardware, program, input data, contexts, sequence lengths and runtime binaries are identical to the saved experiment.

## Completion and validation

- Execution: **77,366 cycles**, from start 162 to global done 77,528.
- Simulation including final drain: 78,848 cycles, with1320 quiet cycles after global done.
- Each KV reader: **65,536 issues,65,536 responses,65,536 outputs,one End**; no reader accounting warnings.
- Output writers: file 118 has 512 tiles, file 134 has 512 tiles, final file 190 has 16 tiles; each emits one End.
- All **2,521,339 injected flits across228 connection keys** have matching arrival counts and ordered sequence/tag/private-mode hashes. This verifies delivery/header ordering, not arithmetic payload correctness.
- The original critical window is reproduced exactly:4,689 and4686 outputs over5000 cycles.
- Ordered request prefixes match the earlier capped run. `bounded-request-prefix.json` preserves independently checked counts/hashes so subsequent analysis does not require those old logs.

## Measured throughput

Rates are physical KV tiles/cycle **per reader**, or the mean of the two readers on a common interval.

| Scope | Throughput | Fraction of one-tile/cycle interface limit |
|---|---:|---:|
| Original window 10,000–15,000 | .9375 |93.75%|
| Extended steady interval 10,000–70,000 | **.938017** |**93.80%**|
| Common first-to-last KV output span 4,496–75,674, inclusive | .920721 |92.07%|
| Entire execution, including non-KV phases | **.847090** |**84.71%**|

Individual reader-active rates are.926147(reader104) and.920721(reader120). Reader104 finishes at75281; reader120 at75674. There are4334 cycles from program start until the first KV output, and1854 cycles from the last KV output until global completion. There is also a brief early interruption visible in the timeline. Thus the full-job average is lower than the long steady-state rate, even though the high rate persists well beyond the original window.

## Roofline / capacity bounds

These are **cycle-level bandwidth bounds for the saved mock model**, not physical FLOP/s estimates.

| Bound / measurement | Value |
|---|---:|
| Per-reader output-interface ceiling |1 tile/cycle|
| Ideal paired-KV service time |65536 cycles|
| Largest full-job directed-link demand |**70264 flits**|
| Minimum time imposed by that link at1 flit/cycle |**70264 cycles**|
| Full-job throughput ceiling for the same routed traffic |65,536/70,264 = **.932711 tiles/cycle/reader**|
| Actual fraction of this placement's link capacity bound |70,264/77,366 = **90.82%**|
| Actual time above the link-work lower bound |**7102 cycles**|

The70264-flit link is **(1,4)→(1,5)**. Its two dominant streams are g129→g128 feedback and g112→g115, each32769 flits. Other traffic accounts for4726 flits. The g25 northbound corridor carries69908 flits per link; (2,5)→(2,4) carries69734. This is a shared-link limit, not an unexplained inability of a router to sustain II=1.

The bound counts every injected data, End and reference flit on its deterministic XY route. Actual observed LINK events in the original window are checked against that route and contain no duplicate link-cycle use. Complete arrival-sequence checks confirm all injected work was delivered within execution. A link has at most one transfer/cycle, so the busiest link's total work is a necessary execution-time lower bound. It is **not a promise that a schedule can achieve it**: dependencies, phase ordering, control traffic, PMU activity and startup/drain can impose further costs. Control-plane, PMU-neighbor and offchip traffic are not included in the routed data-plane bound.

The original busy-window mix saturates the same link on all5000 cycles, giving a window-specific ceiling of.9375. The full-job .932711 ceiling uses the complete job's traffic mix, including other phases; these are different denominators and should not be treated as contradictory.

## Payload bandwidth

Each measured KV request is1024 bits:256 scalar positions×4 simulation bits =128 bytes. Both readers together transfer131072 tiles = **16 MiB of KV payload**.

- Ideal paired-reader interface: **256 bytes/cycle**.
- Original busy window: **240 bytes/cycle**.
- Whole execution: **216.855 bytes/cycle**.

These exclude metadata, other tensor reads/writes, and network headers. They are the actual request sizes in the4-bit mock configuration. They are not measured BF16 memory bandwidth or real DRAM performance.

A conventional FLOP/byte roofline cannot be physically validated from this run: the saved MMU `mkMatmulALU` returns unspecified arithmetic results, tensor reads/writes are mocked, and no operating clock is established. No FLOP/s or clock-scaled bandwidth is claimed. The grounded result is how efficiently the scheduled tile traffic uses the simulated interfaces and routes.

## Next limiting factors

To reach1 tile/cycle, placement/packing must remove shared-link traffic; more VCs alone cannot increase a physical link's capacity. Separating g112→g115 from feedback and splitting the two g25 branches remain concrete targets. To improve whole-job throughput without changing steady-state links, investigate the initial non-KV phases, early gap, and final1854-cycle tail. The7102-cycle gap above the link-work bound is potential headroom, not an attribution proving all of it is removable.

## Reproduce

From the repository root, with the retained saved model/runtime:

```sh
python3 investigations/fixed-credit-buffers/run_hybrid_five_vc_full.py --out /tmp/flashdecode-full-repeat
python3 investigations/fixed-credit-buffers/full-five-vc/analyze.py /tmp/flashdecode-full-repeat
python3 investigations/fixed-credit-buffers/full-five-vc/plot.py
```

The runner checks the saved-file and binary hashes, copies the exact inputs, uses a generous500000-cycle watchdog, and requires natural completion, final quiet, exact reader counts and the original window counts. The watchdog was not reached. Local Unix-socket access is required. The analysis writes `results.json` in this directory. Plotting needs matplotlib; the runner and analysis use the Python standard library.

For rebuilding the hardware, see the immutable saved baseline's `COMPILE_FLOW.md` and `rebuild.py`. Large binaries and raw compressed logs remain under `example/out/issue52-study/reverted_s1_c8/hybrid-five-vc-c16-length128-full`; their identities are recorded here. The full run uses the saved passive endpoint profile, whose reader timing was previously verified against the ordinary model.

[Throughput timeline](throughput.png) · [PDF plot](throughput.pdf) · [Numerical results](results.json)
