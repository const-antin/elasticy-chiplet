# Lagos DAM blocking-call profile

Measured 2026-09-09 using the retained Lagos snapshot. Input `peek()` accounts
for approximately 25–32% of chiplet-context elapsed time after start. Actual
enqueue/dequeue time is negligible for this small workload. The fraction does
not increase monotonically with fabric size: 8x8 spends more of its context
time waiting for the Bluesim request/response path than 6x6.

## Method and validation

- 4x4, 6x6, and 8x8, GRID_N=1, depth 20, bandwidth credits/period 1/1.
- Affinity `0-71`: 72 physical cores across four sockets, SMT excluded.
- Three baseline and three instrumented runs per grid, with order alternated.
- An isolated Rust driver and DAM source copy; the existing Bluesim model and
  original driver were reused and their hashes remained unchanged during runs.
- Per-context `Instant` counters around control/input peek, output readiness,
  worker step, dequeue, enqueue, time publication, and epoch arrival. No shared
  profiling lock or per-call logging. Per-cycle elapsed totals provide a
  denominator; epoch-arrival time is added separately.
- Startup through the global start cycle and cycles after start are separate.
  An epoch crossing start is classified by its ending cycle.
- All 18 runs passed fresh numerical-output, location, instruction, completion,
  and repeatability checks. All ran 1,024 simulated cycles with 42 boundary
  transfers. Global done was cycle 877. Startup cycles were 129, 289, and 513.
- 6x6 reused the tiny workload's 8x8 hex inputs and produced the same expected
  output SHA-256. Most chiplets are idle. This is not a fully loaded workload
  or a fixed-duration steady-state benchmark.
- No simulation workers remained after the sweep.

## Results after global start

Percentages are medians of per-run fractions. Each fraction sums the operation's
elapsed time across chiplet contexts and divides by summed context loop plus
epoch elapsed time. Concurrent contexts overlap: these are not additive pieces
of job wall time or estimates of removable overhead. Categories include call
execution and scheduler delays as well as blocking waits.

| Operation | 4x4 | 6x6 | 8x8 |
| --- | ---: | ---: | ---: |
| Input peek | 26.64% | 31.81% | 24.49% |
| Output availability, including Pending/yield loop | 0.48% | 0.62% | 0.73% |
| Bluesim step request/response | 72.08% | 66.86% | 74.08% |
| Actual dequeue + enqueue | <0.001% | <0.001% | <0.001% |
| Epoch arrival, including coordination and waiting | 0.30% | 0.28% | 0.35% |
| Time publication | 0.15% | 0.12% | 0.11% |

Control peeks and remaining loop work account for the small remainder.
Independent medians need not sum to exactly 100%.

| Mean time per chiplet step, median across runs | 4x4 | 6x6 | 8x8 |
| --- | ---: | ---: | ---: |
| Input peek calls combined | 0.972 ms | 1.673 ms | 1.583 ms |
| Bluesim request/response | 2.569 ms | 3.533 ms | 4.811 ms |
| Total loop plus epoch time | 3.601 ms | 5.220 ms | 6.464 ms |

The request/response interval includes socket communication, worker execution,
and scheduling. It is not a measurement of pure Bluesim compute time. Worker
execution can overlap other context operations, so worker CPU time must not be
subtracted from or added to these elapsed-time categories.

Existing process CPU counters, measured over the whole worker lifetime, give
3.237 / 4.312 / 5.781 ms of worker CPU per simulated chiplet cycle for 4x4 / 6x6 /
8x8 respectively. They include the native bridge and kernel execution. This
increase means attributing the entire scaling loss to DAM blocking would be
unjustified; cache, memory, NUMA, scheduling, and worker work variation are not
separated by these measurements.

## Instrumentation comparison

| Grid | Baseline median wall | Profile median wall | Difference |
| --- | ---: | ---: | ---: |
| 4x4 | 4.298 s | 4.053 s | -5.7% |
| 6x6 | 5.559 s | 5.744 s | +3.3% |
| 8x8 | 6.992 s | 7.011 s | +0.3% |

No consistent slowdown is visible across these three-run comparisons; this
does not establish zero instrumentation overhead. Scheduling and run variation
remain. These physical-core-only measurements should not be substituted silently
for the earlier runs that allowed all 144 SMT threads.

## Why peek matters

DAM's `ReceiverCommon::peek()` calls `wait_until_sender(recv_time)` when an
empty channel cannot yet be certified empty at the receiver's current time.
`BasicContextView::wait_until()` can register a signal and park the OS thread
until the peer publishes progress. The bridge calls peek on each connected
input every simulated cycle. By contrast, it normally dequeues an already
peeked item and checks output availability before enqueueing.

Depth-20 buffering does not automatically provide 20 cycles of causal lookahead
on empty channels. Input-time coordination is a meaningful optimization target,
but skipping that wait without a valid progress guarantee would change simulation
semantics. These results do not measure an achievable speedup from removing it.

## Reproduction and evidence

- [Raw results](lagos-blocking-profile.json)
- [Isolated profiling runner](lagos_blocking_profile.py)
- Remote full artifacts:
  `/home/hossfeld/dam-bench-20260909/results/blocking-b0o4qs50/`

Run the script from `/home/hossfeld/dam-bench-20260909` with BSC's `bin` and
`~/.cargo/bin` on PATH. It creates a new isolated driver, removes references to
omitted benchmark targets only in its copied DAM manifest, builds with Rust
1.88 offline, and reuses the cached Bluesim model.
