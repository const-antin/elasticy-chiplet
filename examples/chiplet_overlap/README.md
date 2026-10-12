# IO-PMU overlap demonstration

For the **ten-kernel elasticy hardware simulation**, see [RTL instructions](HARDWARE.md).
For **two tensor-parallel consumers with late activations**, see the
[RTL prefetch/compute comparison](TENSOR_PARALLEL.md).
For the bounded token-backpressure change and RTL regressions, see
[PMU token lookahead](TOKEN_LOOKAHEAD.md).
For **two PMUs with two buffers each and independent reconfiguration**, see the
[regular-PMU Bluesim proof and measured controls](DOUBLE_BUFFER.md).
For **persistent PMUs and interleaved requests**, run `scripts/run_pmu_rolling.py`;
see [rolling-buffer results](DOUBLE_BUFFER.md#persistent-pmus-and-independent-request-streams).
The smaller Rust experiment below remains available as a behavioral comparison.

A runnable scheduling experiment for **IO → Meta → Meta → Meta → PMU**.
The native `Io3MetaPmu` group stores and replays real weight values. A small
controller reserves two weight slots, prefetches the next kernel, waits for the
current kernel's activations, and consumes PMU replay with backpressure.

## Run

With the repository's normal Rust build prerequisites (including `protoc`, the
initialized `hwsim/step_perf_ir` submodule, and a Python version supported by
PyO3), plus `matplotlib` for plotting, run from the worktree root:

```sh
python3 scripts/run_chiplet_overlap.py
```

Open `examples/chiplet_overlap/out/index.html`. It contains comparisons for
independent inputs, dependent kernels, one weight slot, fast memory, and slow
compute. Each case has a JSON execution trace and a PNG timeline. Outputs are
ignored by Git and can be regenerated. `--no-plots` needs no Python packages.
`--binary /path/to/chiplet_overlap` skips building if the example is already built.
The runner respects Cargo's normal environment, including `CARGO_TARGET_DIR`,
`PROTOC`, and `PYO3_PYTHON`.

Run a custom experiment directly:

```sh
cargo run --manifest-path hwsim/Cargo.toml --example chiplet_overlap -- \
  --jobs 8 --words 32 --slots 2 --memory-gap 4 --activation-gap 2 \
  --link-latency 12 --mac-gap 2 --tail-cycles 16 --dependent \
  --output /tmp/dependent-overlap.json
```

Gaps are cycles between scalar transfers/MACs, not bytes per cycle. `words` is
the scalar dot-product length; each scalar occupies a native `Tile` message.
Link latency is paid once per activation vector and once per scalar result.
`tail-cycles` is additional compute latency after the final MAC. Omitting
`--dependent` supplies independent activation vectors.

## What runs

1. Reserve a weight slot before starting DMA. Inject modeled memory-response
   values at the IO group's receive port. IO and all three metadata stages are
   configured as bypass; every weight traverses them before reaching the PMU.
2. The PMU stores a complete kernel weight vector and emits its actual reference
   token. Keep that token until the matching activation vector has arrived.
3. Return the token through the group to trigger PMU replay. Compute consumes
   replayed weights at the selected MAC interval, so a slow consumer exercises
   the native FIFOs' backpressure. Check each replay value and calculate the dot
   product; never substitute an expected output for a computed one.
4. While compute runs, fill another weight slot and receive independent inputs
   when available. A slot remains reserved until compute completes, covering
   weights in flight, stored, or replaying. At most `slots` activation vectors
   are admitted ahead of compute completion. Outstanding results also bound
   compute admission by `slots`.
5. Send the result over the same half-duplex link used by incoming activations.
   In dependent mode, the next activation is derived from that result and
   cannot start arriving until its transmission completes.

The serialized baseline uses exactly the same data, native modules, and timing
parameters, but waits for weights, then activations, then compute, then result
transmission before starting the next kernel. The one-slot case is a stronger
control: it allows communication/memory concurrency but prevents cross-kernel
weight prefetch during compute.

The IO service retains one configuration across these logical compute kernels.
This demonstrates a persistent prefetch service with an explicit admission
controller; it does not implement automatic compiler scheduling or overlap
between reconfiguration images. Weight addresses/order must be known ahead of
time. A data-dependent choice of the next weights would constrain prefetch.

## Results and checks

For the supplied eight-kernel workload:

| Case | Serialized cycles | Overlapped cycles | Speedup | Weight/compute overlap cycles |
| --- | ---: | ---: | ---: | ---: |
| Independent inputs | 2,505 | 1,114 | 2.25× | 560 |
| Dependent kernels | 2,505 | 1,485 | 1.69× | 267 |
| One weight slot | 2,505 | 1,814 | 1.38× | 0 |
| Fast local memory | 1,761 | 816 | 2.16× | 126 |
| Slow compute | 6,113 | 5,168 | 1.18× | 126 |

These are measured **native behavioral simulation** cycles, not RTL benchmark
results. All eight dot products agree with an independent reference in every
case. Overlap counts are intersections of occupied resource intervals, including
transfer gaps and compute stalls, rather than a count of simultaneous useful
MAC and transfer events. The independent case has 263 cycles of three-resource
overlap; the dependent case has zero, as its activation dependency requires.

```sh
cargo test --manifest-path hwsim/Cargo.toml --example chiplet_overlap
```

Five tests check numerical correctness, exact replay, completion, slot bounds,
half-duplex link exclusion, readiness and result dependencies, no weight/compute
overlap with one slot, slow-consumer backpressure, and pipeline boundary cases.

## Interpretation and limits

`T ≈ max(t_comm, t_compute, t_mem)` describes the steady-state target when
independent work can keep all three resources busy. Startup/drain, finite slots,
PMU replay latency, shared links, and true dependencies affect the finite run.
For a strict dependent chain, activation communication and compute remain on the
same dependency path, even when local weight traffic is hidden.

The PMU data path and group pipeline are native simulator modules. DMA timing,
link service, arithmetic timing, and admission scheduling are harness models.
The native PMU abstracts physical storage with an unbounded backing store;
this controller enforces a bounded weight working set rather than exercising
physical BRAM allocation, spill or cache behavior. No mesh routing, physical
bandwidth calibration, or full application compiler flow is included. Local
20-connection tables are unchanged.

To carry this into the full chiplet system, the scheduler needs a persistent
prefetch service with tagged kernel ownership, bounded slot reservations,
weight-ready dependencies, and safe slot release. Hardware qualification must
also exercise shared IO/PMU credits, real storage capacity/spill, routing, and
completion across kernel transitions. The separate cache-backed IO-PMU smoke
test validates the new hardware group's basic path; this demo does not remove
the ordinary-PMU backend's previously recorded elaboration blocker.
