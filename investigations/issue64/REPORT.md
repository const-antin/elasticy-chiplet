# Issue 64: real-workload investigation

This is the historical investigation at `958c3343`. See [PRODUCTION.md](PRODUCTION.md)
for the subsequent production changes and their validation. Temporary paths below
record the original runs; the compact JSON evidence remains in `results/`.

Base commit: `958c3343` (`feat/non-chiplet-design-fabric`). Worktree branch:
`investigate/issue-64`. The real `tiny_linear_two` graph was compiled and placed
on the one-chip 9×10 fabric cut into 4×4 DAM nodes. Scalar width 4, mock tensor
reads/writes, placement seed 42, 24-entry data_out FIFOs. Native models use C++ -O0
and passive event logging; no functional fix is included in the baseline.

## Observed failure

Two independent executions did not finish by cycle 5,000 and produced identical
queue, credit and handshake summaries. The final logged IU/OU/handshake
activity was cycle 729. One readiness response remained stranded. All six native
model classes were compiled from the same recorded trace-source hashes; runtime
artifact hashes were unchanged. The router reconstruction and credit-counter
recurrence checks both reported zero errors.

**The alternating-target/reset explanation does not explain this workload.**
There were zero credit resets. Each observed data source used one fixed
(destination coordinates, input port, stream ID). Every data injection had a
matching readiness response. Seven readiness grants were generated, six responses
reached their source handshakes, no end tokens were consumed, and there were no
overlapping grants. These are first, unfinished streams—not repeated visits to
old destinations. This run neither proves nor disproves reset safety for all
possible later stream transitions.

## Credit accounting and occupancy

Coordinates below are `(x,y,port)`; counts exclude credit-free control messages.

| Sender | Destination | Data admitted | Credits spent / accepted returns | Final outstanding | Destination FIFO final occupancy |
|---|---|---:|---|---:|---:|
| IO (0,3,0) | PMU (1,4,0) | 59 | 0 / ignored at corner | 31 | 24 |
| IO (0,5,0) | PMU (1,6,0) | 69 | 0 / ignored at corner | 31 | 24 |
| PMU (1,4,0) | MMU (1,5,0) | 21 | 21 / 7 | 14 | 14 |
| PMU (1,6,0) | MMU (1,5,1) | 21 | 21 / 7 | 14 | 14 |
| IO (3,9,0) | PMU (2,9,0) | 48 | 48 / 34 | 14 | 14 |
| PMU (2,9,0) | MMU (3,7,1) | 17 | 17 / 3 | 14 | 14 |

The two full FIFOs each contain data from **one sender**, so destination-port
fan-in is not what fills them in this reproduction. Normally controlled sources
obey the 14-credit window; no counter increment above 14 or overflow occurred.

Both exceptional readers report `corner=1`, `relevant=0`, and a counter that
stays 14 for every admitted data flit. Return-credit router traces show 28 and 38
credits respectively reaching those source routers, but the IU's corner branch
ignores them. Their 31 outstanding flits are a finite saturated pipeline:
24 in data_out, 6 across three two-entry router FIFOs, and 1 in the IU buffer.

The source of the exemption is `VCInterconnect.set_location`: it passes each
DAM node's local origin as the credit-exempt scheduler corner. In the old
replicated layout that position was reserved. In the new one-chip cut, nodes 4
and 8 have actual IO units at their origins `(0,3)` and `(0,5)`. They are therefore
mistakenly allowed to send data without spending credits. A monolithic chip's
corner would remain global `(0,0)`, so this is a semantic difference introduced
by the cut, not merely different simulator timing.

## Exact blocked response

1. The MMU at `(1,5)` requests output readiness from the PMU at `(2,3)` at 708.
2. The PMU grants readiness at 723. Its response reaches router `(1,3)` at 727,
   in the right-input **VC1**, addressed to `(1,5)`, ejection port 1.
3. The response is **at its FIFO head**. It is not behind data in that VC.
4. The next hop `(1,4)` has two data flits in its top-input **VC0**, waiting for
   its full 24-entry data_out to PMU input 0. That FIFO is full from 717 onward;
   the top VC0 FIFO is full from 718 onward.
5. The generated `METH_RDY_put_top_a()` requires **all four** incoming VCs to
   have space. Full VC0 consequently blocks the response's empty VC1 too.
6. Without that response the MMU cannot forward its output, so it stops draining
   its inputs. The upstream PMUs then stop draining the reader data, preserving
   the full FIFO that blocks the response. The wait cycle cannot resolve itself.

The stalled response has not even reached the node seam at y=4→y=5. Its immediate
blocker is within the native router hierarchy, so making a DAM transport channel
deeper does not address this chain.

The generated readiness condition is:

```cpp
RDY_put_top_a = t0a.notFull && t1a.notFull && t2a.notFull && t3a.notFull;
```

The other directional ingress methods have the same dynamic-demultiplexing
coupling. A fifth control VC alone would not fix this observed deadlock: this
response is already in a different VC. Independent admission is also required.

## Controlled experiment

The same workload, placement, inputs and 24-entry FIFO **complete successfully**
with the sole functional change below, in a separate source/model copy:

```diff
-input_units[iy][ix][ip].set_location(absolute_x, absolute_y, x, y, x, y);
+input_units[iy][ix][ip].set_location(absolute_x, absolute_y, x, y, 0, 0);
```

| Measurement | Original node-origin exemption | Global-chip-origin experiment |
|---|---:|---:|
| Outcome | Stalled through cycle 5,000 (two identical runs) | Completed |
| Execution cycles | No completion | 1,419 |
| Global done cycle | None | 1,548 (start 129) |
| Peak outstanding data per flow | 31 | 14 |
| Peak destination data_out occupancy | 24 | 14 |
| Readiness grants / delivered replies | 7 / 6 | 14 / 14 |
| Consumed stream end tokens | 0 | 14 |
| Credit resets | 0 | 0 |
| Final outstanding data | 118 | 0 |
| Final nonempty data-router FIFOs | 7 | 0 |

Occupancy peaks are reconstructed at cycle boundaries.

The successful run has 244 final quiet cycles and zero counter-recurrence or
router-reconstruction errors. Every injection still has a matching readiness
reply, and there are no overlapping grants. Thus this workload can run with the
existing 14-credit windows and 24-entry queues without any target-reset changes,
credit-pool redesign, extra VC, or larger FIFO.

This is a one-chip diagnostic change, not a production patch for all chiplet
modes. The original worktree retains the reproduction behavior. The diff is
preserved in `corner-experiment.diff`; the experiment sources/models and logs
are `/tmp/issue64-corner-source`, `/tmp/issue64-corner-models`, and
`/tmp/issue64-corner-run`.

## Potential solutions and limits

1. **Correct the credit-exemption location first.** Derive the scheduler injection
   corner from the actual chip/design, or explicitly identify scheduler injection
   ports. Do not infer it from every DAM node's local origin. Preserve legitimate
   per-chip behavior in chiplet mode; hardcoding global (0,0) everywhere is not a
   complete general patch. This experiment establishes sufficiency for the
   reported tiny_linear_two workload at depth 24.
2. **Fix cross-VC admission coupling.** The ingress API must expose readiness
   independently for each VC (or provide correctly checked per-flit admission).
   The current argument-demultiplexing method ANDs all VC guards. Preserve flow
   ordering, credit routing, and backpressure while changing that interface.
3. **If stronger control liveness is needed, isolate it end to end.** Separate
   egress queues and privileged-first arbitration only help visible FIFO heads.
   A control VC or separate control path must also have independent injection,
   hop admission and draining. A fifth VC alone does not cure the observed
   cross-VC readiness guard, and the current response already uses VC1.
4. **Establish any remaining credit bound using legal streams.** Exercise target
   revisits only through the real readiness/end protocol; account for old return
   credits still in transit and for actual per-port fan-in. Use assertions on
   aggregate outstanding reservations and buffer occupancy. The direct IU
   alternation probe cannot establish this. No reset over-issuance or multi-sender
   FIFO overflow was observed in either real run here.

This investigation does not claim a universal deadlock-freedom proof or validate
flash decode C1/C2. Those workloads should be traced after correcting the topology
semantics before attributing their stalls to an unbounded legal credit window.

## Artifacts

- Compact measured evidence: `results/baseline-*.json` and `results/global-corner-*`.
- Complete logs and event ledger: `/tmp/issue64-real-trace/`.
- Workload preparation: `/tmp/issue64-tlt/`.
- Trace source snapshot: `/tmp/issue64-trace-check/`.
- Traced model binaries: `/tmp/issue64-traced-models/`.
- The two small BSV probes show interface-level behaviors only. In particular,
  arbitrary alternation at mkVCInputUnit bypasses the legal handshake protocol
  and must not be cited as evidence of unbounded legal-program occupancy.
