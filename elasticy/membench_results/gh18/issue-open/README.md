# Issue-opening historical reconstruction

Exact source reconstructed under build/gh18-issue-open from 8431eacc plus the recorded reproduction patch. Original source fingerprint matches. Hardware files remain unchanged; a modern harness supplies missing mode programs and payload checks. Shared dependency C sources were checked unchanged against 8431eacc. The original baseline program is unchanged.

run_comparison.py performs a bounded sequence:
1. Seven small-fabric smoke cases (four workers, 180-second simulation timeouts). Baseline preflight must pass; failures in other original modes are retained.
2. Wait for the current store-overlap 35-case full gate, keeping the active source untouched.
3. Extend current hardware to the complete matching 104 full cases with at most 14 simulations; reuse existing results. Failures are recorded individually.
4. Build the issue-era full fabric once (one-hour build timeout).
5. Reproduce N2 baseline at both limits with payload checks and compare all four throughputs against issue-opening archives. Stop for investigation if they differ.
6. Run the matching 104 issue-era full cases with at most 14 simulations. Retain correctness failures/timeouts without publishing invalid throughput.

The full simulation timeout is 1800 seconds per case. Current and historical sweeps are serialized to respect the 14-simulation budget. progress.json records states and individual failures. The graph watcher is separate and refreshes the full-fabric PDF as evidence changes. The historical reconstruction must not receive modern PMU fixes simply to make old tests pass.
