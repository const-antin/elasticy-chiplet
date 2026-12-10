# Elasticy RTL freeze

**Compact schedulers and IO (2026-10-16):** Twenty configuration slots and
twenty pending requests per input port; pending records retain only requester
state. IO literal generation and ragged extent tables are removed. See the
[implementation and validation report](scheduler-area.md) for storage sizes,
configuration compatibility, checks, and SRAM mapping requirements.

**Pipelined row/column sums (2026-10-12):** Sixteen arithmetic stages replace
the remaining combinational BF16 reduction chain, preserving exact fold order.
The 68 shared reduction datapaths retain their adder count; compact per-client
result queues support one tile/cycle and independent backpressure. See the
[design notes](pipelined-matmul-neighbor.md) and
[current reduction validation](reduction-validation.json).

**Alternating interconnect FIFOs (2026-10-12):** Both regular and PMU meshes
alternate PipelineFIFO/BypassFIFO neighbor inputs, bounding internal forward
and backward dependencies to two router stages without additional payload
slots. This removes the 216 PMU slots added by the earlier ready-cut version.
Matmul and standalone BF16 dot retain their 16-stage arithmetic pipelines.
See the [design notes](pipelined-matmul-neighbor.md) and
[interconnect validation results](retiming-validation.json).

**Standalone IO/MO:** [independent operator area targets](operators/README.md)
include complete Verilog hierarchies and a Design Compiler import script.

**Compact interconnects (2026-10-10):** The current delivery has 20-entry local
setup and destination tables, five data VCs, single-entry elastic data/PMU queues,
and 65-bit encoded control queues inside the 128-bit wire interface. Full RTL
regeneration, all 54 module structural checks, and the storage/source/output hash
audit passed. The row/column append lane-mux optimization is included. See the
[layout reference](../../designs/interconnect-area-v3/layouts.c.txt) and
[control RTL validation](../../designs/interconnect-area-v3/control-validation.json).
The [regression report](../../designs/interconnect-area-v3/regression-validation.json)
records passing results for 79 cases across the broad run and focused reruns.
These are RTL checks, not mapped area or timing results.

**Scheduler configuration BRAM (2026-10-08):** IO, CU, MMU, and PMU configuration
tables now use synchronous BRAM. Full RTL regeneration, synthesis-content audit,
and all 55 per-module structural checks passed. See the [implementation and validation report](scheduler-bram.md).

**isca-rtl-v2 (2026-09-30):** Full RTL regeneration passed after merging main's PMU fixes through `4f794be2`. The generated hybrid VC initial token grant is 3 and its destination payload FIFO depth is 5; the 20-source-per-route limit is unchanged. All freeze features are retained. See the [v2 design-preservation and verification report](v2-release.md).

This directory contains the frozen GRID_N=4 design: Bluespec sources under `../src`, the self-contained Verilog hierarchy under `generated`, and the reproducible build and synthesis audit. The current file list, counts and check results are in `generated/manifest.json`; see [validation](validation.md) for the original release.

To regenerate after changing Bluespec code, run from the repository root with Python 3, BSC and Icarus Verilog on `PATH` (this update uses BSC 2026.07.1 and Icarus 13.0):

```sh
python3 hardware/rtl/build.py --unlimited-bsc-memory --static-check per-module
```

The same command handles both a fresh checkout and incremental changes. It uses BSC dependency tracking in `elasticy/build/rtl-freeze`, regenerates `hardware/rtl/generated`, and reruns all release static checks without simulation. No DAM installation or external-memory simulator is required. `BLUESPECDIR` may point to a nonstandard BSC library installation; otherwise it is resolved from the compiler executable.

For a clean rebuild without deleting the existing cache, add `--build-dir /tmp/elasticy-rtl-clean` using a new empty directory. To change the delivery directory, add `--output /path/to/generated`. Do not edit BSV sources during a build: the builder compares source hashes before and after generation and rejects a changed source tree. `--package-only` is available only after successful generation with unchanged source hashes.

Static checks allow 600 seconds per module; use `--static-check-timeout SECONDS` on slower hosts. Their process-family memory limit is controlled independently by `--max-physical-gib` (default 11 GiB). `--unlimited-bsc-memory` disables limits only for BSC generation.

Build commands, compiler output, and measured peak memory are retained under `elasticy/build/rtl-freeze`; source and output hashes, compiler version, resource counts, and static-check results are recorded in `generated/manifest.json`. The successful v2 uncapped compilation peaked at 18.44 GiB. The source profile and implementation are reproducible; absolute diagnostic paths in the manifest can differ across workspaces.

For ASIC synthesis, use top `ElasticyRTL` and read `generated/files.f` relative to `generated/`. All listed Verilog dependencies are included. Additional simulation and tool regression commands are documented separately in [validation](validation.md).

The build fixes `RTL_FREEZE`, `SYNTHESIS`, `HYBRID_VC`, and `SIM_SCALAR_BITS=16`. It invokes BSC directly and never DAM. `ElasticyRTL` is the release top, with ordinary valid/ready signals. Its BSV core `mkRTLFreezeTop` has the full GRID_N=4 topology and 16x16 tiles. Its functional ports are host NoC ingress/egress and independent external memory masters. No profiling pins are part of the release top.

`generated/files.f` lists the exact self-contained Verilog hierarchy. The build resolves and includes necessary BSC library primitives, strips only explicitly marked synthesis `translate_off` regions, preprocesses with `BSV_NO_INITIAL_BLOCKS` and `SYNTHESIS`, rejects residual nonsynthesizable constructs and file-loaded primitives, and checks every module structurally with Icarus against exact child port signatures. The temporary validation signatures do not enter the release; all actual implementations are delivered. This bounded check does not claim full flattened hierarchy elaboration. It does not treat omitted dependencies or black boxes as successful generation. Output hashes and compiler settings are recorded in `generated/manifest.json`.

BSC BRAM1, BRAM2, and RegFile primitives provide real functional storage without initialization files. BRAM2 is write-first and optionally output-pipelined; simultaneous cross-port writes to the same address are outside its contract and must be avoided by the caller. RegFile provides synchronous writes and asynchronous reads. Replace these primitives with equivalent ASIC macro wrappers during physical implementation; there is no SRAM macro library in this freeze. Startup control must initialize valid/mapping state before reading uninitialized storage.

External payloads are 4096 bits (512 bytes) per beat, with 64-bit byte addresses and 512 byte strobes. The AXI-style size field is extended to 4 bits and encodes a full tile as 9; this requires a matching external endpoint and is not standard AXI4. PMU payload, tile tags, successor kind, and successor page are independent address spaces; see the bus source for exact records. External memory responders and software/file loaders belong only in testbenches or the host.

The release target is synthesizable complete Verilog, not mapped ASIC timing/area signoff. See `source-integration.md` for the source/fix ledger and the approved design under `docs/superpowers/specs/` for the full scope.

Interface and implementation details: [host and IO](host-and-io.md), [external PMU memory](docs/external-memory.md), [arithmetic](arithmetic.md), and [PMU mesh](pmu-mesh.md).

The [DC report](dc-ci.md) records the historical flat-check timeout and the subsequent partitioned checks. The multihot correction below passed DC; together with the unchanged partitions’ prior passes, all 16 partitions have passing checks. This does not claim flat ASIC mapping or an area result.

The release command explicitly disables BSC heap and physical-memory caps at the user’s request; measured peak usage is retained in the build log directory. Only one compiler is run at a time. Without `--unlimited-bsc-memory`, the builder applies its configurable heap and physical-memory limits. Static checks remain separately bounded. No full-chip functional Verilog simulation is required for this area-estimation delivery.

## DC one-hot shift compatibility fix (2026-10-01)

`U64_TO_MULTIHOT` now shifts a 128-bit one and then zero-extends the mask to the
4096-bit tile. Both ALU paths share this helper. The `x < 128` condition is preserved as an upper-bit zero test, including
rejection of inputs with nonzero upper bits. The conditional mask is also
128 bits, with zero-extension after the conditional. This removes
the tile-wide shift expression reported to trigger DC's internal assertion
`VER-37`. The first narrowed-shift attempt still failed DC at the following
range-comparison assignment ([run](https://github.com/Chang-Tun-Yu/elasticy_area/actions/runs/36935575825)),
so the follow-up removes that comparator and narrows the conditional.
The revised ALU [passed DC](https://github.com/Chang-Tun-Yu/elasticy_area/actions/runs/36936392916)
at area-check commit `4790d8f7`: setup, analyze, elaborate, current_design, link,
check_design and latch checks all report PASS. The
[partitioned v2 DC run](https://github.com/Chang-Tun-Yu/elasticy_area/actions/runs/36794628673)
passed the other 15 Elasticy partitions; `mkSharedALU` was the sole failing
Elasticy partition.

The release audit rejects sized literal-one shifts whose signal-slice index
cannot address the full result width, and numerical less-than comparisons
against power-of-two constants wider than 128 bits. These patterns are checked
in every packaged module on each regeneration. This is a targeted BSC-output check, not
a general Verilog width analyzer. A scan of the v2 delivery found one such
shift and one wide range comparison, both in `module_computeTile.v`;
the BSV operation occurred in both ALU paths. The other 13 tile-wide literal-one shifts build runtime address masks
and require their full result width, so they are retained.

Run the audit regressions with:

```sh
python3 -m unittest discover -s hardware/rtl/tests -p test_build.py
python3 hardware/test/RTLFreezeArithmetic/run.py TestMultihot
```

The published `isca-rtl-v2` tag is immutable; this follow-up fix is on
`isca/rtl-freeze` after that tag.

This follow-up packages the DC-passed `module_computeTile.v` leaf with the other
53 Verilog files unchanged from v2. Only `ALU.bsv` changed among BSV sources;
`computeTile` is a `noinline` boundary with identical ports and child instances,
and the legacy `mkALU` instantiations are excluded by `RTL_FREEZE`. The full
parent rebuild was stopped before packaging; this follow-up uses modular leaf
replacement at the existing noinline boundary. The manifest records the exact
leaf compiler command, baseline, source/output hashes, and incremental scope;
it does not claim a completed full regeneration for this follow-up. All complete
module bodies, dependency closure, resource counts and top pins are rechecked.
The normal full-build command above remains the canonical reproduction path for
arbitrary future source changes. The `--package-only` mode still requires a matching successful full-build
source record; use the normal full-build command after source changes.

## Resource-cell boundary contracts

`cell-contracts.json` records BSC method conflict/order fingerprints and port /
combinational-dependency fingerprints for the CU, MMU, and PMU resource cells.
This release was fully regenerated; the fingerprints provide a baseline for
checking later reuse of the system-level RTL. They do not themselves package an
incremental release or replace numerical/stream regression tests.

After a successful build, compile the transparent boundary probes against that
build's consistent `.bo` cache (without `-u`), then capture their contracts:

```sh
mkdir -p elasticy/build/cell-contracts
LC_ALL=C bsc -verilog -show-method-bvi \
  -p +:elasticy/build/rtl-freeze/objects \
  -bdir elasticy/build/cell-contracts -vdir elasticy/build/cell-contracts \
  hardware/test/RTLFreezeArithmetic/ReductionBoundaryProbe.bsv
python3 hardware/rtl/capture_cell_contracts.py --probes elasticy/build/cell-contracts
```

Use `--compare PATH_TO_PREVIOUS_CELL_CONTRACTS_JSON --output NEW_JSON` to require
matching contracts before considering caller reuse. Also retain the exact old
caller source/output hashes and account for every changed dependency. A match
checks these interface assumptions; internal behavior is checked separately.
