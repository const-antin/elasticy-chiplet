# Llama16 asynchronous IO checkpoint (R4)

One complete placed Llama 3-8B layer, BS1/context8192, 16 chiplets, grid_n=5,
composed from 96 real Bluespec models in DAM. Local hop latency is 1 cycle;
package hop latency is 10 cycles. Each chiplet shares one read and one write
credit per cycle. Mock tensor IO measures read admission, not physical DRAM
bus occupancy or numerical correctness.

| Measurement | Result |
| --- | ---: |
| Start after instruction programming | 4,218 |
| Last final-output End | 66,481 |
| Start-to-final-output-End cycles | 62,263 |
| Primary read tiles | 922,528 |
| Read-admission MBU | 92.6039541943048% |
| Simulator-reported wall time | 2,939.2625219 s |
| PMU spill / reload tiles | 0 / 0 |

MBU = 922528 / (16 * 62263). The denominator includes all execution gaps.
Final fabric idle occurs at 66,622, another 141 cycles after final output End;
the 322-cycle quiet suffix is separate. Setup/programming is excluded.
Exact reader-address coverage, output/End completion, and 2,320 PMU records
were audited. The result summary retains all 96 worker-log hashes.

The IO group contains an IO engine, one existing PMU, and three Meta units.
Independent request/store and execution contexts allow later static reads to
prefetch into the same 1,024-frame PMU. Phase-tagged read arbitration, in-flight
request-credit reservations, and a registered-ACK memory-lane repair are included.
The latter adds one small transport slot per memory lane; it does not enlarge
PMU SRAM or introduce a deep prefetch FIFO.

## Known limits

The strict four-state invariant is **not proven**: 20 IO units retain 32,534
unexplained unit cycles (`reader_request_window_full`), corresponding to 543
otherwise unused chiplet read slots. Empty reserved pages are not relabeled as
full payload storage. PMU-only reload requests still use phase255; this run had
zero PMU reloads. The later R6 demand-allocation/per-tile-credit candidate is not
included in this checkpoint and must receive its own full-layer qualification.

![Original-phase reads and conservative gap categories](phase-and-gaps.png)

## Evidence and reproduction

`summary.json`, `endpoint-summary.json`, `addresses-and-spills.json`, and
`source-provenance.json` retain the measured endpoint, address proof and hashes.
The matching full logs, encoded instructions, layouts, model binaries and audits
remain at `/home/hossfeld/.cache/elasticy/llama-async-20261127-v3/credit-hardware-v4`
on Lagos; the immutable program is referenced by the source provenance. Large
binary/trace artifacts are not stored in Git. This directory alone is not a
self-contained rebuild bundle.

Component regressions are `scripts/run_io_pmu_async_phased.py`,
`scripts/run_io_pmu_five_ahead.py`, and
`scripts/run_address_stream_file_request_identity.py`. Runtime regressions:

```sh
cargo test --offline --manifest-path elasticy/sim/dam/runtime/Cargo.toml --bin elasticy-dam --test memory_lane_clock
```
