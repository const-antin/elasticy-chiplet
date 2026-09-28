# Mamba CU operand waits on the winning 12,773-cycle run

This is an observational replay on the same cached hardware, graph and encoded
instructions. The parent capture records configuration and FIFO state every cycle
from 6,200 through 11,000. The table below uses the steady-state window
**[8,350, 10,000)** and only cycles with the mapped BinaryMap configuration active.
The final replay result and capture identity are recorded separately in
`trace-provenance.json`.

## Actual operand absence

A pipeline FIFO stores `Maybe#(ChannelMessageBits)`: 297 bits for a 296-bit
message. Bit296 is its valid/occupied bit. The cached generated
`mkReconfigurableCOMPUTE_DIRECT.cxx` transfer predicate tests this bit on the
input and its complement on the next internal FIFO; this is occupancy, not an
arbitrary stale payload. `ReconfigurableScalarUnit.bsv` attaches each configured
operand only when that FIFO is nonempty. `BinaryMap.bsv` requires both operand
wires before computing and consumes both when its output is acknowledged.

| Lane | Operator | Configured cycles | Operand0 absent | Operand1 absent | Meaning of operand0 / operand1 |
|---|---|---:|---:|---:|---|
| 0 | Mul | 1,650 | 180 | 1,217 | feedback / decay |
| 0 | Add | 1,650 | 1,279 | 114 | Mul result / update |
| 1 | Mul | 1,612 | 156 | 61 | feedback / decay |
| 1 | Add | 1,612 | 144 | 1,169 | Mul result / update |
| 2 | Mul | 1,650 | 1,224 | 46 | feedback / decay |
| 2 | Add | 1,650 | 826 | 642 | Mul result / update |
| 3 | Mul | 1,650 | 0 | 133 | feedback / decay |
| 3 | Add | 1,650 | 131 | 1,204 | Mul result / update |

These absence counts can overlap. They are **not additive, exclusive attribution
of all cycles**. Lane1 reconfigures before the window ends, so its last 38 cycles
are excluded. The window also includes draining near the end of the state loop.
An absent operand proves that operator cannot execute at that sampled state;
it does not identify why that producer is late.

## What this establishes

- **Lane0 is principally waiting for its decay side stream.** Its Add input from
  Mul is consequently absent much more often than the update input.
- **Lane1 and lane3 are principally waiting for the update side stream at Add.**
  Their Mul operators already have both inputs available on 1,456 and1,517 cycles,
  respectively. Mul's output is occupied while both operands are present on 1,452
  and1,492 cycles. This is consistent with the downstream Add being paced by its
  missing update input; it is not a measured count of blocked output cycles.
- **Lane2 has a substantial feedback-path wait.** Mul lacks feedback on 1,224
  cycles while decay is absent on only 46. This lane has a separate Mul, Add,
  Broadcast and feedback-PMU route, unlike the fused Mul/Add groups of other
  lanes. Its Add also waits for both upstream streams at different times. The
  producer/feedback trace is needed to distinguish recurrence transit time from
  PMU/meta scheduling and side-stream timing.

The same arithmetic Mul/Add endpoints have different available operands across
lanes. This evidence does not support a single global memory-bandwidth cause or
an inference of a scheduler correctness bug. It also does not prove that ALU
throughput is saturated: most observed limiting states lack an operand.

## Exact physical mapping

- Lane0: group 308 at(4,4), chip5 `compute_units_0`; Mul stage0 ports0/1,
  Add stage1 ports0/2.
- Lane1: group 311 at(4,6), chip9 `compute_units_0`; same stage/port mapping.
- Lane2: Mul group 297 at(6,2), chip2 `compute_units_0.cu2`, stage1 ports2/0;
  Add group 291 at(5,6), chip10 `pmu_units_1.cu1`, stage4 ports1/2.
- Lane3: group 313 at(6,8), chip14 `compute_units_0`; same mapping as lane0.

## Reproduce the analysis

```
python3 investigations/new-models/performance/mamba/critical-path/analyze_cu_operands.py \
  /path/to/capture \
  --output /path/to/cu-operand-occupancy.json
```

The decoder rejects captures that do not reach cycle 10,000. It records exact TSV
hashes, physical ports and the full joint occupancy distribution. The TSVs and
capture scripts are identified by the adjacent provenance report.

`output_enqueued` is a zero-width PulseWire in this simulator introspection and
cannot be counted. The input-message Wire value is not a validity indication;
only the FIFO's Maybe-valid bit is used. An occupied output FIFO can dequeue and
enqueue in the same cycle, so occupancy alone cannot prove an ALU backpressure
cycle or a committed operation count.
