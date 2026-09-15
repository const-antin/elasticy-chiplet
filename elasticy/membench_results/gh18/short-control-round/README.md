# Completed bounded short-stream control round

Checkpoint: ../checkpoint-before-control-round. Two candidates attempted, neither retained. Both passed all eight initial payload checks but failed the performance gate. No full-fabric builds or timeout reruns. The broader N4/8/16 matrix and backpressure tests were not run because rejection was already justified by the gate. All accepted source hashes and the full binary still match the checkpoint. The experimental source and small binary were restored to that checkpoint.

| Small-fabric measurement | Checkpoint | Broad bypass | Retirement-only bypass |
|---|---:|---:|---:|
| Baseline N2 limit2 read | .467153 | .470588 | .415584 |
| Baseline N2 limit20 read | .533333 | .507937 | .410256 |
| Internal loop N2 read | .507937 | .500000 | .344086 |
| Repeat N2 read | .731429 | .474074 | .675462 |
| Baseline N128 read | 1.000000 | .500061 | .977799 |

Attempt1 forwards accepted lookahead metadata to all consumers in the same cycle. Its generated schedule adds do_ack as a blocker of phase8_issue_load_req, explaining the near-II2 larger-stream throughput. Attempt2 forwards only to retirement and removes that new blocking relationship; nevertheless overall short-stream performance worsens. The remaining cause has not been isolated; no third refinement was attempted.

Each attempt retains its source, patch, compiler log, schedule, payload-checked measurements and comparison. These small-fabric experiments are excluded from throughput.pdf. Summary and precise regressions are in summary.json and attempt*/gate-status.json.
