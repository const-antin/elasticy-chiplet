# Delayed activations and two tensor-parallel consumers in elasticy RTL

Run from this worktree, with BSC, Icarus and (optionally) matplotlib installed:

```sh
python3 scripts/run_chiplet_tensor_parallel.py --bsc /path/to/bsc
```

The runner compiles `ChipletTensorParallelTest.bsv` into Verilog, runs five
controls, checks the results and saves `out/tensor_parallel_regular/index.html`,
`timeline.png`, `report.json`, build logs and individual simulation logs.
Use `--no-plots` without matplotlib. `--report-only` checks existing logs and
regenerates the report. `--skip-build` reuses the executable only if sources and
build flags are unchanged. `--jobs` limits concurrent simulations (default 2).

## Experiment

Ten independent activation vectors are offered every 5,000 cycles, beginning
at cycle 4,096. This initial warmup allows the first weights to reach the PMU;
it is the same in all controls. Kernel k's result is due at cycle
`4096 + (k+1)*5000`. The on-time reference begins receiving at the start of its
interval. Late-input controls start 2,000, 2,064 or 2,128 cycles into the
interval, repeating that jitter pattern. Receiving 64 activation words takes
254 cycles. Arrival timing is identical across late-input controls and does
not wait for slow compute. A finite ten-vector activation inbox holds backlog.

Each kernel computes a 64-element dot product, partitioned along its reduction
dimension across two concurrent consumers:

```
w[k,i] = 64*k + i + 1
x[k,i] = k % 7 + i + 1
partial[0] = sum(w[k,i] * x[k,i], i=0..31)
partial[1] = sum(w[k,i] * x[k,i], i=32..63)
y[k] = partial[0] + partial[1]
```

The real IO group issues all 640 weight reads. Weights traverse IO, three
bypassed metadata stages and the non-passthrough regular linked-storage PMU. The PMU's reference handshakes gate
replay until the activation is ready. Two finite 32-word endpoint FIFOs route
the disjoint weight shards into independent BSV integer MAC rules. The runner
checks all 20 partial sums and all ten reduced results independently.

Normal MAC issue spacing is 128 cycles; 2× effective compute provision uses
64 cycles. Each consumer performs the same 32 multiplications. The speedup is
a fixture throughput parameter, not a physical PCU replication experiment.
Both partials must finish before a 256-cycle modeled reduction/result transfer.
The following kernel cannot compute until that transfer finishes.

Demand fetching waits for the kernel's activation and reserves one weight
vector. Prefetching reserves at most two vectors, including all filling,
buffered and replayed weights, and can fetch the successor while current
compute runs. Both modes use the same 48-cycle weight-beat spacing. Next weights
are known ahead of time; the inputs are independent, unlike the earlier
cross-kernel dependent-chain demo.

## Verified RTL results

| Case | Completion cycle | Mean cycles/output | Missed deadlines |
| --- | ---: | ---: | ---: |
| On-time, prefetch, 1× compute | 53,622 | 5,000 | 0/10 |
| Late, demand fetch, 1× compute | 77,124 | 7,051 | 10/10 |
| Late, demand fetch, 2× compute | 57,284 | 5,067 | 10/10 |
| Late, prefetch, 1× compute | 55,622 | 5,000 | 10/10 |
| Late, prefetch, 2× compute | 53,638 | 5,000 | 0/10 |

The combined late-input case finishes in **53,638 cycles**, only 16
cycles after the on-time reference, and its tightest deadline margin is
**331 cycles**. Its weight/compute overlap counter records
653 cycles; much of the weight transfer happens while
waiting for the late activation. The two compute partitions overlap for
19,520 cycles. These figures describe actual RTL events,
not a requirement that all resources remain busy.

The table rounds the measured 4,999.89-cycle mean intervals to 5,000.

Validated with BSC 2026.07.1 and Icarus 13.0. The build contains no never-firing
rule warnings, and the completed run logs contain no FATAL or ERROR diagnostics.
Every run checks 640 weight reads/replays, 20 partial sums, ten final sums and
all 50 resource intervals. Each Icarus run can take several minutes.

## Why the faster provision can catch up

The latest full activation arrives 2,382 cycles into its interval
(2,128 cycles of delay plus 254 receive cycles), leaving 2,618 cycles until
the deadline. A normal consumer needs 3,969 cycles from first to last MAC,
before adding replay startup and result transfer; it cannot meet that deadline.
The faster consumer needs 1,985 cycles, leaving room for those overheads.
Prefetching removes the roughly 3,025-cycle weight transfer from this critical
path. Weight bandwidth remains unchanged and is sufficient for the offered
5,000-cycle period. The RTL traces, rather than this budget alone, determine
whether the actual handshake/PMU overhead fits.

## Interpreting the controls

The five cases are on-time/prefetch/normal compute and all four combinations of
prefetch and compute provision with late activations. Every case must finish
in hardware, drain both End streams and produce identical numerical results.
The checker also verifies exact activation arrival schedules, readiness before
compute, concurrent execution of both tensor partitions, MAC issue spacing,
reduction dependencies, slot bounds and the deadline accounting. No final
padding or output substitution is used.

A constant input delay can shift an entire output stream without reducing its
steady rate. Accordingly, the report measures **both output interval and
missed deadlines**. Prefetching alone may sustain one output per 5,000 cycles
but deliver those outputs too late. Compute headroom shortens the post-arrival
work enough to finish inside the original interval. Neither implies 100%
arithmetic utilization or recovery from insufficient average input bandwidth.

The experiment uses the actual elasticy IO/PMU RTL, with two BSV fixture MACs.
It does not instantiate two complete chiplets or mapped PCUs, implement a
physical activation broadcast/collective network, or provide a production
prefetch scheduler. Memory responses, activation arrival and reduction/link
latency are supplied by the fixture. The regular `BSV_PMU` backend and Icarus route
match [the hardware demo](HARDWARE.md). The separate
[two-PMU proof](DOUBLE_BUFFER.md) executes regular PMUs in Bluesim. Local 20-connection limits are
unchanged.
