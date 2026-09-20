# Resumed validation, September 18, 2026

The earlier `/tmp/hybrid-*` and `/tmp/long-wire-*` artifacts were absent when
validation resumed. Earlier results remain historical results, not a fresh
signoff on the current uncommitted integration changes.

Fresh checks:

- `python3 -m unittest tests.test_hybrid_vc_model -v`: PASS, 21 tests.
- Unrestricted relocated, bidirectional horizontal/vertical boundary test:
  compilation interrupted in `/tmp/hybrid-resume-boundary` after several
  minutes in the setup retry rule; no simulation verdict.
- Same boundary test with `HYBRID_BUDGETED`: running in
  `/tmp/hybrid-resume-budgeted`; also interrupted during retry elaboration.
  Interruptions reduced concurrent compiler resource use and are not proof
  of a protocol failure or a completed timeout test.
- Actual `mkChipletSystem`, `HYBRID_VC` and `CHIPLET_SYSTEM`, default 2×2
  chiplets with GRID_N=1 and the full 128-source bound: compilation timed out
  after 900 seconds in `/tmp/hybrid-resume-chiplet`, while elaborating the
  implicit condition of the first setup rule. No simulation verdict.

Each hardware build uses `tests/run_hybrid_system_probe.py`, with commands
and compiler schedules retained in its build directory. No passing verdict
is implied by a running compilation.

The user additionally requested `dynamic_combined_elasticy` performance.
Prepare a single fixed set of generated program/configuration/input artifacts
and reuse it across backends. Do not compare independently regenerated
placements. `scripts/run_decode_layer.sh` is not run unchanged: it deletes
its output directory and its encoding step writes the repository's existing
`elasticy/instructions.hex`. Use isolated generation, encoding and simulation
directories instead. No compiler changes are authorized or required by the
transport ABI.

Fresh STeP compilation succeeded using Python 3.11. Placement/DF simulation
encountered Symbolica's existing-instance license guard; it was not bypassed.
Saved `example/out/issue52-study/s1_naive` program protobuf matches the fresh
compile, and all ten regenerated numeric sidecars match byte-for-byte.
Its placement requires 4×4 chiplets, local GRID_N=1, scalar width=4; it cannot
be used with the default single-chip executable. Identical private run
directories are staged under
`/private/tmp/decode-hybrid-validation.Rl8E34/fixed-4x4/{baseline,hybrid}`.
Instruction SHA256:
`26284a382ee95860b6b67d042121d8f64ba3cb2c9c01da2bac5bd0bd7bfa863c`.
The matching baseline build is pending; no decode RTL performance result
is available yet. The saved study's failed DAM run was a sandbox socket
permission failure, not evidence of a program deadlock.

The user suggested more synthesis boundaries and separately compiled DAM
tiles. Setup/source/destination already have synthesis boundaries; pending
queue logic is inlined in setup. An isolated synthesized queue timed out
after 120 seconds at each of capacities 16, 128 and 320; the 16-entry build
spent significant time in `oldest` and `eligible`. The queue's standalone
`enq` elaborates quickly, unlike its conditional use after reservation in
the full setup rule. Selector structure and caller inlining are therefore
being investigated separately, without reducing capacity.

The current DAM `NodeWorker.bsv` and protocol-v3 runtime expose legacy
data/credit lanes. They do not yet support the hybrid typed edges, three
control classes or per-VC reservation interface. A DAM hybrid result cannot
be obtained simply by setting `HYBRID_VC`; an adapter and cycle/capacity
equivalence validation would be required. Current hardware attempts use raw
Bluesim. The legacy Make dependency scanner also scans inactive conditional
imports; the baseline build was switched to direct dependency compilation
(`b_compile_mono`) to avoid elaborating unused hybrid packages.

## DAM / Bluesim continuation

The user explicitly selected Bluesim, not Verilator, and subsequently allowed
a small boundary FIFO / approximately one extra cycle if sustained throughput
is preserved. This permits investigating a registered local boundary adapter;
it does not authorize enlarging interior or destination buffers. Any added
slots, latency, and differences from the original raw boundary must be reported.
The previous requirement for exact same-cycle remote readiness is therefore
not a prerequisite for this investigation. No adapter has been validated yet.

The pinned local DAM dependency is available in this worktree through an
ignored symlink. Offline runtime tests passed (11), and Python backend tests
passed (14). These exercise the existing backend, not hybrid boundary support.

The new 2×2-chiplet, local GRID_N=2 preparation completed successfully in
`/private/tmp/hybrid-dam-n2.Ec5WEs`: STeP/DF preparation, placement/codegen and
all ten reader hex sidecars. `prepare-with-sockets.log` and `run_flow.log`
contain the run. Approved local-socket access resolved Symbolica's misleading
existing-instance error without changing its license checks. This is program
preparation, not a hardware execution or performance result. The old N1
placement must not be substituted for these N2 artifacts.

The balanced pending selector passed its focused behavior probe and allocation
regression. An isolated 16-entry synthesized wrapper compiled in 13.1 seconds,
but 128 entries still timed out after 600.7 seconds after elaboration, without
producing a `.ba` file. Production-capacity compilation remains unresolved.

N2 instruction encoding then completed in the private `encoder` subdirectory:
130 records, SHA256
`e63b7086986cfa0450d563dd08ac082624dc8a594daedc7197a00fefd43c4060`.
The repository's `elasticy/instructions.hex` was not overwritten.

The first registered data adapter passed its isolated private128/span127,
blocked-private fallback32/span31, two-cycle empty-path latency and drain
checks. Independent review then found a valid mixed-VC recovery case that could
overflow a per-VC skid despite unused bank capacity. That version is NOT a
generally correct adapter. A correction sharing the same four physical slots
with oldest-eligible removal and a directed regression is in progress.

The unchanged raw boundary regression passed after the new router dequeue/
held-mask interface. The router suite also passed all three partitions (4 VCs/
8 slots, 2 VCs/8 slots, 3 VCs/6 slots), including four simultaneous injection
and ejection streams at count32/span31 and all seven negative cases per
partition. Artifacts: `/tmp/hybrid-registered-router-regression`.

A narrower pending wrapper exposing only setup's five used methods compiled
at 16 in 10.2 seconds but still timed out at 128 after 180 seconds post-elaboration.
This has not solved full-topology compilation; 384 was not attempted in that
experiment.

## September 20 continuation (supersedes the build status above)

Both legacy and hybrid local `GRID_N=2`, 2×2-chiplet Bluesim DAM models have
built. The hybrid descriptor reports 110 lanes, 43 data words, four data VCs,
depth-two data/control banks and four registered boundary skid slots. Artifacts
are `/tmp/legacy-dam-n2-model` and `/tmp/hybrid-dam-n2-model`; neither uses
Verilator. Banked synthesis cuts retain all 384 setup-pending entries.

The destination metadata table now has a compile-time
`HYBRID_DESTINATION_CONNECTIONS` limit, initially 20, independent of grid size
(and clamped to the topology's source count). This is a checked workload bound
per destination input, **not** a 20-token buffer or a global E2E admission cap.
It tracks private connections and completed source-generation records too;
overflow fails explicitly rather than waiting or evicting records. Payload
depth remains 24. Focused tests accepted 20 sources with topology bound 384,
rejected the 21st, and verified an override of two rejects the third. Transparent
waiting/reclamation at the cap is not implemented.

The first actual `dynamic_combined_elasticy` baseline run stopped at cycle 153:
`AddressStreamFile: short or malformed hex word`. The staged files were emitted
for the dataflow simulator (eight hex digits per floating-point scalar), whereas
the RTL tensor reader requests 1,024-bit, address-indexed words. Those files are
not valid RTL tensor memory images. No performance conclusion follows from that
failed run. Identical timing/control runs are now using the existing
`DAM_MOCK_TENSOR_READS=1` and `DAM_MOCK_TENSOR_WRITES=1` switches; metadata reads
remain real. Such runs do not establish numerical correctness or real-file I/O
performance. The encoded program remains unchanged: 129 instructions plus its
header, with the SHA256 recorded above.

Fresh baseline/hybrid long-wire program runs are also in progress. Earlier
measurements in `long-wire-program.md` remain historical until those finish.

### Baseline v1 checkpoint

Both dynamic timing/control runs and all four long/short Counter/Printer runs
subsequently completed. Current measured results, exact inputs and JSON reports
are preserved in [baseline-v1/README.md](baseline-v1/README.md). Dynamic hybrid
took54,413cycles versus53,173legacy, with matching structural sink events.
Long-wire hybrid sustained1.0tokens/cycle versus0.69953legacy and took1,358versus
1,417total cycles; short hybrid took1,227versus1,183. No overall completion or
numerical-correctness claim follows; the new separate DAM lifecycle test is WIP.
