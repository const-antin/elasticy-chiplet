# Short-stream control follow-up

Base: pushed commit c0b4164a. Root hardware remains untouched. Small fabric first; full-fabric PDF excludes these experimental results.

Previous retirement-only CReg attempt introduced read-issue blockers on token acceptance and idle consumption. This follow-up tests alternative scheduling and credit buffering.

- Attempt1: fresh-token retirement bypass with a separate acceptance commit rule and original conditional consumer clears. All eight initial payload checks pass. N2 limit2 read improves 0.467153 to 0.470588, but N1 limit2 regresses. Not retained.
- Attempt2: canonical acceptance/consumption events, plus a registered-token handoff at the terminal BRAM response. Removes attempt1's retirement bypass. First compile rejected a reconfiguration/BRAM CReg/diagnostic ordering cycle; revised guard uses configured state like the existing response path, with state-write conflicts excluding concurrent reset. Building in build/gh18-short-control-canonical.
- Attempt3: four-entry reference FIFO, allowing deeper acceptance for ordinary mode only. Repeat, accumulation and parallel modes retain one pending reference. FIFO order is preserved when active-chunk state is empty; matrix cleanup and reconfiguration clear the queue. Built independently from accepted source in build/gh18-short-token-queue.

Gate: eight exact payload checks, comparing regular N1/N2 (limits2/20), internal N2, repeat N2, accumulation N2 and regular N128. Broader 37-case small matrix and focused backpressure checks only for a promising candidate.

## Scheduling refinements

Attempts2/3 each passed eight payload tests but introduced a do_ack blocker on read issuance, reducing regular N128 reads to ~0.5. Neither is retained. Attempt2 used a single-sender consumption PulseWire; attempt3 directly dequeued the FIFO from multiple consumer rules. Both structures prevent potentially concurrent rules from firing even when their actual consumption branches are exclusive.

Attempt4 changes attempt2's consumption event to mkPulseWireOR. Attempt5 routes attempt3 FIFO consumption through a single dequeue rule driven by mkPulseWireOR. These refinements aim to preserve the original issue/retirement concurrency. Correctness still depends on active/queued/chained state permitting at most one actual token consumption each cycle, verified with ordered payload tests and subsequent backpressure controls if performance is promising.

## Latest gate outcomes

Attempt4 (response handoff with OR consumption event): eight payload checks pass; long N128 and repeat N2 match accepted performance. Regular N2 limit2 still regresses (read0.447552 vs0.467153; store0.429530 vs0.441379), so rejected. Both first measured cycles are unchanged and the last read is six cycles later, so this is a real completion regression, not merely an earlier start expanding the timing window.

Attempt5 (FIFO with OR consumption event): rejected for correctness on the first N2 case. do_ack retained a potential FIFO clear, blocking the separate dequeue rule and replaying a reference. Stopped the simulation early; its trace is compressed beside the case. No passing result is claimed.

Attempt6: route matrix cleanup through a separate clear event/rule as well; normal dequeue has no potential clear operation, preserving concurrent enqueue/dequeue. Root source and full-fabric PDF remain accepted c0b4164a.

Attempt6 passes all eight payload checks. Regular N2 is exactly unchanged at both limits, and long/repeat/accumulation controls match accepted rates. N1 limit20 read improves0.262295->0.296296 but store regresses0.313725->0.290909; limit2 has a sub-1% gain. No retained candidate and no full-fabric build. Deeper queue capacity is not the missing N2 improvement in this test.

Attempt7 removes the response-chain rule from attempt4 and forwards a newly accepted ordinary reference directly into the existing terminal-request chaining branch. Uses OR consumption events and clear-over-accept priority so an immediately consumed reference cannot be saved and replayed. Tests the last remaining arrival window: a token accepted in the same cycle as the terminal request. It adds no new read-control rule.

## Completed outcome

All37 small-fabric cases passed exact payload checking for attempt7. No candidate is promoted: N2 limit2 read improves0.467153->0.474074 (two cycles, store unchanged), but N4 limit2 read regresses0.805031->0.785276 and store0.752941->0.739884. N2 limit20 read improves0.533333->0.561404 but store regresses0.571429->0.507937. Ordinary N8/16/128, repeat N1/2/4/8/16/128, accumulation controls and retile32 retain their measured rates. Some internal-loop short cases also regress. No focused backpressure builds or full-fabric rebuild were undertaken for this unfavorable tradeoff.

The published source remains c0b4164a, with an empty tracked diff. The full-fabric PDF is unchanged. All jobs launched for this round have finished or were explicitly stopped; no background simulation/build is left running by this round.

Reference-return trace analysis is in reference-return-timing.json. At accepted N2 limit2 each terminal store enqueues its reference one cycle later. After the first three startup chunks, enqueue-to-reference-acceptance takes10–12 cycles (mean10.069). This interval includes transport, queuing and acceptance, and is not claimed to be pure wire latency. The four-entry queue left N2 performance exactly unchanged. The next useful investigation is the reference return path and logical-credit timing; these results do not establish an absolute hardware throughput ceiling.
