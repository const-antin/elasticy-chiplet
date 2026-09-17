# PMU small-stream qualification

This archive records the configuration-selected pool change described in
[the implementation note](../../../docs/pmu-small-stream-pool.md).
The matched hardware baseline is commit `5f29ef98119dd1955a5699427355dfb9ef8c1d36`.
Model and source hashes are in `provenance.json`.
The frozen baseline and candidate differ only in the PMU core, its wrapper,
and the configuration type; compiler binaries and build settings match.
`hardware-comparison-scope.json` records that check.

Completed validation:

- 112 full-fabric PMU points: ordinary, scalar/grouped accumulation, repeats,
  both retile directions, and additional externally routed ordinary controls.
- 46 shuffle cases against 46 matched controls; 46/46 have identical transfer windows.
- 18 flash-decode configurations against 18 matched controls, using identical
  placements, protobufs, and inputs. All boundary-transfer counts match.
- 100 ordinary/repeat focused cases, 94 scalar-accumulation cases, and 49 paired
  capacity comparisons (98 executions); focused runs span three configurations.
- 69 paired accumulation retention/capacity cases (138 executions), including
  externally retained results and repeated reads.
- 24 internal-loop accumulation comparisons, four existing PMU regressions,
  the neighbor-sharing regression, four compiler-hint tests, and 62 Python tests.

The largest flash cycle ratio is 1.008178430 for `s4_naive`
(171,182 before, 172,582 after).
See `flash-comparison.json` for every difference, including changes below 1%.
The largest microbenchmark port-rate reduction is 0.025903% for
`repeat`, N=256, limit=2.

`full-sweep.json` and `matched-control-sweep.json` retain both sides of every
matched point, including counts and cycle bounds.
`throughput-comparison.json` and `.csv` use inclusive port windows:
`count / (last_cycle - first_cycle + 1)`. The benchmark CLI uses the same
inclusive calculation. Exported raw timing records preserve older reported
values as `legacy_exclusive_throughput` where applicable; their `throughput`
field is recomputed from the unchanged counts and cycle bounds. The shuffle comparison retains its
historical metrics and adds explicitly named inclusive first-round rates for
throughput cases. Repeat input rates are constrained by the repeat factor;
scalar reduction output rates depend on the reduction length.
The reported limits are requested limits; the optimized pool can reserve more
sets, as specified in the implementation note.

N=1 is excluded from the performance sweep. The largest retile fixtures use
feasible row-group geometries; their matched baseline reruns replace the four
original infeasible control points. No eligible final point was skipped.
Short grouped accumulation, short-section retile, and large spilling streams
retain lower rates; this archive does not establish a universal .9 floor.

The fabric tests use four-bit lanes. Flash uses mock tensor reads/writes and
checks hardware flow, completion, stop consistency, and cycle counts. It is not
a floating-point attention accuracy test. Distinct-payload focused tests cover
the new path's arithmetic and ordering. Synthesis area and clock frequency
were not measured.

Raw logs, snapshots, encoders, and paired-run scripts remain under
`elasticy/build/gh51-n2-pool`. The ordinary full sweep is reproducible with
`python3 elasticy/test/run_throughput_sweep.py --self-loop-baseline --work /tmp/pmu-pool-work --output /tmp/pmu-pool-sweep`; focused driver
commands are in the implementation note. The additional external controls,
internal-loop accumulation pairs, and saved flash cohort are documented by the
archived per-case metadata and the scratch qualification scripts.
