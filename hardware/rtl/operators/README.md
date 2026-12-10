# Standalone IO and MO area targets

These are complete synthesizable Verilog implementations of one configurable
IO stage and one configurable MO stage from `isca/rtl-freeze`, at 16 x 16 BF16
(4096 payload bits). They are ready for technology mapping; no mapped ASIC area
is claimed by this delivery.

| Operator | Top module | Self-contained source list |
| --- | --- | --- |
| IO | `mkStandaloneIO` | `io/files.f` |
| MO | `mkStandaloneMO` | `mo/files.f` |

Each directory includes every instantiated module and a manifest with source
hashes, output hashes, instance counts, compiler options and elaboration results.
Run synthesis separately for each top. Do not compile both directories into the
same library: they contain copies of common dependencies.

## Area boundary

The wrappers instantiate the actual `mkReconfigurableIOUnit` (stage 0) and
`mkReconfigurableMetaUnit` (stage 1), including runtime configuration, physical
lane selection, passthrough logic and internal operator state. All four physical
lanes and all runtime configurations remain externally controllable.

The boundary adapter is combinational. Neither target adds payload FIFOs or an
identity register. In a PSG those interstage FIFOs and the shared identity
register belong to the surrounding group. Scheduler, NoC, other operators,
external memory and memory controllers are excluded. Any internal storage
already instantiated by the operator remains included. Use this same boundary
for other standalone operators when normalizing Table II to MO. Group area
still includes its interstage storage and group control; it is not just the
sum of these operator measurements.

The IO exposes the real external address request / tile response interface;
there is no file-backed memory model or dummy response source. It uses the
same `RTL_FREEZE`, `SYNTHESIS`, `HYBRID_VC`, `SIM_SCALAR_BITS=16` settings as the
full-fabric release. In particular, IO request credit gating/accounting is
already excluded by the production `RTL_FREEZE` path; this target does not add
it back or change that behavior.

## Synthesize

Use the same technology libraries, clock period, IO constraints and mapping
options as the fabric report. In separate Design Compiler sessions, after the
normal library setup:

```tcl
set operator io
source /path/to/hardware/rtl/operators/read.tcl
# Apply the existing fabric-flow clock and IO constraints, then compile.
# Report total hierarchical area, including child modules.
```

Repeat with `set operator mo`. The script selects the correct top and analyzes,
elaborates, links and checks its complete hierarchy. It does not set timing
constraints or invoke technology mapping. Alternatively, read the paths in
`files.f` relative to their containing directory in the existing area flow.
The clock is `CLK` and the active-low synchronous reset is `RST_N`.
Do not tie off runtime configuration, identity, lane data/space, or IO memory
ports during measurement: doing so can optimize away supported functions.

## Boundary protocol

- Present `identity_value` each cycle, as the enclosing group's identity would
  be presented. This is an always-enabled combinational input.
- For every lane, present `lanes_N_drive_head` as the packed BSV `Maybe` FIFO
  head (top bit valid), and `lanes_N_drive_output_space` as downstream capacity.
  Hold a valid input unchanged until `lanes_N_consumed` is asserted.
- `lanes_N_produced` is a packed `Maybe` describing an **accepted output transfer
  in that cycle**. Capture it whenever its valid bit is set. It is not an
  independent ready/valid offer: an operator may suppress production when
  output space is absent. Supply output space independently of produced-valid.
- Configuration and IO request/response use the usual BSC `EN_` / `RDY_`
  handshake. Respect every ready signal. The IO credit grant methods and
  completion/error outputs are exposed as in the production operator.

## Rebuild and verify

From the repository root, with BSC and Icarus on `PATH`:

```sh
LC_ALL=C python3 hardware/rtl/operators/build.py
python3 -m unittest discover -s hardware/rtl/tests -p test_build.py
```

The script sequentially generates both operators, packages only their actual
reachable dependencies, audits for nonsynthesizable constructs, fully elaborates
each hierarchy with Icarus, and simulates the packaged Verilog. The smoke test
checks exact all-lane passthrough (including End), asymmetric downstream stalls,
configured IO external-memory reads and MO counter generation, output identities,
End delivery and completion. It is boundary validation, not an exhaustive
regression of every existing IO/MO opcode.

Validation completed with BSC 2026.07.1 and Icarus Verilog 13.0. Both full
hierarchy elaborations and the packaged-RTL smoke test passed; see
[validation.json](validation.json). The release-audit unit suite passed all
12 tests. The 2026-10-16 update regenerates these operators together with the full-fabric
RTL after removing IO literals and ragged tables. The DC import script's paths and top selection were checked using
stubbed DC commands; actual DC mapping remains to be run by the area flow.
