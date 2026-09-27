# Additional pure helper candidates

- `firstShuffleBucket`: four actual call sites,128-entry priority search. Pure combinational noinline:0.448→0.276s (1.62×), allocation0.920→0.600GB.32-call stress1.752→0.294s.65536 comparisons PASS including every one-hot/one-clear mask and zero/all ones. Commit5b73c73d.
- `metaRender`:12-call slice7.812→5.958s,24.550→21.327GB allocation, includes package overhead.65536 runtime comparisons PASS and raw padding bits identical. Commitabdd44f9. Wholeoperator measurements still needed.
- `add_tile` in scalar-width1 mode:256 signed1-bit lane additions are exactly XOR. Four-call slice1.671→0.197s (8.48×), allocation3.311→0.474GB;16-call6.004→0.221s. Actual patched function compared against baseline for65536 inputs at each width1 and4 (fallback), both PASS. No interfaces/rules/state changes. Wider scalar implementations remain unchanged.
- Rejected: making128-entry dynamic row-head selector noinline,16calls0.284→1.244s and0.677→3.017GB allocation (worse). No source change.

These are measured slices, not full PMU/system improvements. Deferred full-core run still measures baseline versus routing-only snapshots; combining extra candidates requires a new named manifest and separate run.

## Arithmetic with original rule expansion retained

A more representative slice includes two competing bank writers, eight conditional write sites each, original split attributes,256-bit payloads, completion FIFOs, and backpressure. Only addition changes. Both versions retain515 generated rules. Baseline9.619s/16.472GB allocation; packed5.307s/7.895GB (1.81× time,52% less allocation). Cycle comparison PASS131072cycles: writer completion counts and rotating bank contents match every cycle. Peak RSS did not improve (364→414MB); allocation reduction is not a peak-memory guarantee.

## Pure decoder inside split-rule arbitration

A16-entry pure lookup decoder drives bank selection inside the unchanged split structure. Four conditional call sites yield35 rules: inline0.481s versus noinline0.426s; PASS131072cycle/backpressure comparisons. Eight sites yield515 rules: inline was manually stopped at134.201s (exit-15, no completed baseline), whereas noinline completed5.725s/7.969GB allocation with515rules. This demonstrates superlinear interaction between decoder expressions and scheduling in a synthetic slice. It is a censored timing comparison, not a measured whole-PMU speedup; the515-rule pair has not passed equivalence because its baseline did not finish. The smaller comparison addresses the risk that hiding pure expressions could alter arbitration. Whole-PMU gates remain required.
