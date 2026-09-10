# DAM / Bluesim composition prototype

Build two toy Bluespec arithmetic nodes as independently reusable simulator artifacts.
Compose instances in Rust DAM contexts without rebuilding the Bluesim artifacts.
Use depth-20 data channels with one-cycle forward and returned-capacity latency.
Execution must be truly concurrent, using isolated persistent processes if necessary.

The DAM checkout starts at hwsim's pinned commit
`8771934ce6074bea0d8d901cf787aae8983ae42e`. Add a nonblocking, non-time-advancing
enqueue readiness query with an explicit unknown/progress-needed state. A whole
hardware node must keep executing when one output is full. No simulated cycles
may be silently skipped by a blocking enqueue.

Each hardware node has a small generic boundary protocol: input availability/data,
output readiness, one-cycle stepping, output transfer and input consumption.
The demo uses an incrementer and a doubler, including backpressure, and runs both
orders from the same compiled artifacts. A monolithic BSV reference uses the same
nodes and depth-20 FIFOs. Compare all observed output values and cycles.

Keep real hardware cycle timing separate from wall-clock measurements. Demonstrate
concurrent CPU execution; do not claim that tiny-node IPC overhead yields speedup.
Document the adapter contract and limitations for future arbitrary BSV nodes.

Ruling: work directly in the user-requested new folder; existing files and submodule
dependencies remain untouched. User approved either processes or threads provided
execution is parallel. Use focused tests for channel timing and end-to-end fidelity.
