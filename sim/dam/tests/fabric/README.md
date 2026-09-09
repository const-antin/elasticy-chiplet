# Fabric runtime checks

Run the Rust geometry, budget and abortable-epoch tests:

```sh
cargo test --offline --manifest-path sim/dam/runtime/Cargo.toml fabric
```

Cross-check every grant and transfer in six deterministic workloads against the
actual `src/Interconnect/ChipletBandwidth.bsv` implementation:

```sh
BSC=/path/to/bsc python3 sim/dam/tests/fabric/check_bandwidth.py
```

The differential harness uses independent request/transfer rules, so a blocked
transfer cannot suppress a bandwidth request. It covers periodic refill,
round-robin allocation, parked grants, stopped requests, receiver backpressure,
zero credits, bypass, and replacement of a consumed grant for the next cycle.
Build outputs live in a temporary directory and do not touch chiplet model caches.

Run the real DAM/process coordination tests with lightweight protocol-v2 peers:

```sh
python3 -m unittest discover -s sim/dam/tests/fabric -p test_runtime.py -v
```

These bind local Unix sockets (the Codex sandbox may require an escalated run).
They exercise depth-20 traffic in order under throttling, zero-bandwidth queued
traffic, >64-lane geometry, collective completion, the cycle cap, peer failure,
and hardware-error logs with exit0; every launched worker must be reaped.
