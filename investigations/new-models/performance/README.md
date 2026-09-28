# Model performance investigation

Work starts from published `0d3ce979` after both hardware programs completed.
The active target includes both compute and memory ceilings. The previous >80%
roofline estimate is being tested, not assumed.

## Controlled memory-cap sensitivity

The unchanged Mamba graph, placement, instructions, runtime binary and cached
hardware completed in **9,408 execution cycles** when the shared read-credit
refill was raised from 2 to 128 tiles/cycle (write refill remains 1). Baseline
was **14,061 cycles**. This is a diagnostic 33.1% cycle reduction, not a speedup
on the original substrate and not a no-interconnect-congestion experiment.
The remaining 9,408 cycles still include physical transport, local throughput,
dependencies, phase scheduling and residual I/O constraints.

`memory-sensitivity.json` retains runtime grant counts and both cycle windows.
`memory-sensitivity-provenance.json` identifies the driver and command. The
probe reused the baseline runtime JSON with only `offchip_read_refill` and
`run_dir` changed, with `DAM_MOCK_TENSOR_READS=1` and
`DAM_MOCK_TENSOR_WRITES=1`. It returned exit code 0 and global completion.

Source-tile roofline fractions use the execution window; the driver's pool
utilization uses all pool cycles, including configuration/quiet overhead.
They are different measurements. The baseline grant totals include 63 extra
reads beyond graph tensor-read counts for both models. Neither represents
measured physical DRAM traffic; these are credits in the hardware simulator.

The host's full-port counters were zero, which excludes host boundary queue
backpressure as observed there but does not exclude congestion within the BSV
routers and virtual channels.

See `PLAN.md` for the diagnostic sequence. Static packing/link and dynamic
phase analyses are in progress; no candidate performance change is adopted yet.
