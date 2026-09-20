# dynamic_combined_elasticy: Bluesim/DAM evaluation

Status: both timing/control runs completed. The hybrid took2.33%more execution
cycles on this workload. This is not a numerical correctness result.

## Workload and configuration

- Actual compiled `dynamic_combined_elasticy`, local GRID_N=2, 2×2 chiplets.
- 129 instructions plus count header; identical instructions in both runs,
  SHA256 `e63b7086986cfa0450d563dd08ac082624dc8a594daedc7197a00fefd43c4060`.
- Scalar simulation width4, boundary budget1transfer/cycle, bypass disabled.
- Both backends are actual Bluesim workers connected by DAM, not Verilator.
- `DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1`: tensor reads return zero
  and writes are discarded. Metadata/selector reads remain real. The ordinary
  reader sidecars emitted for dfsim are not valid wide RTL memory images; the
  initial unmocked baseline stopped at cycle153 with a malformed-word error.

## Results

| Backend | Execution cycles | Global done cycle | Final simulated cycle |
|---|---:|---:|---:|
| Legacy | 53,173 | 53,311 | 53,504 |
| Hybrid | 54,413 | 54,551 | 54,784 |

The baseline starts at cycle138; the difference between global done and the
final simulated cycle is the collective quiet-suffix/epoch completion check,
not additional application work. All four workers acknowledged location and
configuration; completion reported no outstanding boundary traffic. Wall time
was556seconds for legacy and1,158seconds for hybrid while other simulations/
builds ran concurrently, so this is not a simulator-speed benchmark. Hybrid
used1,240additional hardware execution cycles; the long-wire streaming benefit
does not translate into a speedup for this application/configuration.

All three output sinks have exactly matching ordered structural event sequences
(`st`, end flag and tile/outer-end kind), matching shapes, and exactly one outer
end each. The comparison uses `scripts/analyze_cross_sim_io.py`'s actual log
parser, ignoring cycle numbers only when comparing event identity:

| File/sink | Events including outer end | Legacy final event | Hybrid final event |
|---|---:|---:|---:|
|116|513|51,574|52,195|
|132|513|51,943|52,933|
|159|17|53,310|54,506|

These checks validate stream structure, not numerical tensor values or ordering
among indistinguishable payloads. The separate numbered-token transport and
Counter/Printer tests supply the exact payload-ordering evidence.

## Comparison limitations

The unchanged legacy DAM backend uses depth20 host channels and one host tick
per hardware cycle. The registered hybrid backend uses depth1 channels and two
host subphases per hardware cycle. Those implementation differences are
explicit: this is a comparison of the two configured backends, not an isolated
same-boundary-buffer protocol experiment. Do not count host channel depth as a
claim about preserved physical RTL payload capacity, or compare aggregate
boundary message counts as payload throughput: the hybrid has additional
control and feedback planes.

The earlier raw-Bluesim long-wire Counter/Printer experiment isolates the
E2E credit-window effect with matching fabric geometry and payload capacities;
its results and final-code rerun status are documented separately.

## Artifacts

Prepared program: `/tmp/hybrid-dam-n2.Ec5WEs`.
Isolated runs: `/tmp/hybrid-dam-n2-runs.jk9Yic/{legacy,hybrid}`.
Each backend's `run/report.json`, `run/completion.log`, per-worker logs and
`driver-mocked.log` contain the measured result. Models are
`/tmp/legacy-dam-n2-model` and `/tmp/hybrid-dam-n2-model`.

The preparation's dataflow trace was deliberately stopped at its15-second
deadline. Its partial visualization, including one shape warning, is not a
completed golden execution and is not used to certify RTL output correctness.
