# N32 B2L failure

Build97052 succeeded. Run68911 was interrupted with Ctrl-C (exit130) after
observing over1.3 million repeated issues of vp73/index0. Harness reported
child processes stopped and instructions restored. No valid throughput result.
Full trace retained with verified gzip roundtrip. No jobs remain active.

Early trace shows first token capture and acceptance11730; first subblock ends
12190. Control first subblock ends12090. At16880 a store token vp13/st2 is
accepted for chunk_col14, then another token captured16900. Later reads repeatedly
visit recycled-looking page references. These are observations, not a diagnosed
root cause. Investigate first payload divergence and whether transparent initial
store-token acceptance snapshots row-head metadata before its same-cycle update.
Retirement tests cover ordinary mode, not parallel retile head-table timing.
