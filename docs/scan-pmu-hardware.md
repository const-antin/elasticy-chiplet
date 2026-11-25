# Four-lane Scan-PMU hardware

`PMU_SCAN` selects a longer ordinary four-lane PMU pipeline with one unchanged
Memory unit, eight generic Meta units and six generic Compute units. There is
no attention-specific arithmetic primitive or arbitrary intra-group router.

Physical stage order:

```
Memory M1 M2 C1 M3 C2 M4 C3 M5 C4 M6 C5 C6 M7 M8
```

Inactive units pass through their lanes. The recurrence returns through the
external interconnect, whose feedback path must provide the required bandwidth.
SRAM capacity is unchanged; the 16 four-lane pipeline boundaries contain 64
elastic tile entries, 40 more than the ordinary five-stage pipeline. Existing
group boundary queues are additional. No area/frequency claim follows from this.

`ScanPMUConfig` extends the regular PMU configuration with Meta 4–8 and Compute
2–6. Configuration slots describe physical positions, including gaps. A regular
PMU config in flagged hardware uses Memory/M1/M2/M3/C2 and bypasses the remaining
slots. Without `PMU_SCAN`, the ordinary group remains the five-stage pipeline.
IO and MMU embedded memories are unchanged. Old routed-scan configs are not
compatible; DAM's `--pmu-scan` build identity is `pipeline15-v2`.

Select can supply its own private constant trigger/trip-count controls under
this flag. Only committed initial-value emissions advance its invocation counter;
stalls, final feedback drainage and output End retain their normal semantics.
The compiler must retain physical inputs for dynamic/shared controls. Encoding
uses the same `PMU_SCAN` flag as hardware. Set `HWSIM_PMU_SCAN=1` when running `pnr` and build the DAM node with
`--pmu-scan`. The packer anchors eligible m/l/O recurrences, checks
four-lane routing and emits a native configuration for each fitted group.
For parallel placement across a 4×4 array, set `HWSIM_CHIPLET_MODE=1`,
`HWSIM_CHIPLET_GRID_X=4`, `HWSIM_CHIPLET_GRID_Y=4` and
`HWSIM_CHIPLET_GRID_N=5`, then use the hierarchical annealing settings in
[the placement guide](chiplet-annealer-experiment.md).

## Reproduce the standalone tests

```
python elasticy/test/run_scan_pmu_hardware.py --bsc /path/to/bsc
```

The checked-in BSV fixtures pin complete compiler-emitted configurations, so
this runner does not require Rust or regenerate a program. It checks:

- Autonomous Select at 16 bits: payload/framing, one and three iterations,
  two interleaved contexts, stalls, End, feedback drainage and reconfiguration.
- Three m/l/O recurrence shapes and expanded m/l bodies, each at 1/2/8/32/64/128
  independent contexts plus an output-stall scenario: 42 scenarios total.
- 2,048 state updates/scenario, exact output/End counts, empty queues, and no
  off-chip PMU spill/reload. These datapath tests use four-bit synthetic data;
  they do not validate numerical attention.
- Elaboration of the production PMU group including scheduler/handshake wrapper.

The scan tests emit per-tile cycle timestamps. In the measured stationary window
(discard first/last 256 tiles), one context gives II=17; eight contexts give
mean II=2.1199; 32/64/128 contexts give II=1. These are datapath results, not a
production-mesh, DRAM-bandwidth or full-layer speedup measurement. Chunking must
interleave independent states to hide recurrence latency.
