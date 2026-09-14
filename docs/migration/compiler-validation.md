# Compiler reconciliation validation

The compiler starts from `697b85e106cbf7c2ea74135458497ffc65e1fbe9`
(`wip/pnr-passes-and-diagnostics`). Verified PMU/memory behavior was ported as
changes, preserving the WIP chiplet placer, shared-meta/CU migration, and
unified address code generation.

Ported verified-only commits, in order:

- `95c4fbf`: internal PMU feedback excluded from physical lane allocation and routing.
- `ffefc05`: FlashDecode Select initializer timing-datapath width.
- `25ff33f`: refresh reader plans without requiring DFSIM.
- `7318498`: retain numeric metadata and selector payload identity.
- `a939057`: preserve scalar reader shape and derive stream boundaries.
- `6070bb8`: require a phase-crossing input's actual path to reach buffer storage.
- `0ba8234`: prevent metadata counters from suppressing Scan lowering.
- `27e6da5`: retain singleton source invocation axes in linear reader walks.
- `725dd3d`: restore StaticReassemble's final outer boundary.
- `4986d7d`: rewrite logical boundaries for data-based reference replay.

Additional compatibility change `61451e0` emits IndexedPulse for indexed
reference readers, preserving their trigger rank. The corresponding RTL
IndexedPulse implementation is included in this consolidation.

## Reconciliation adaptations

- Kept unified BSV IO emission instead of reverting to legacy IO tags.
- Added the explicit AddressStreamCfg `scalar_metadata` flag, true for
  SelectGen/MetadataGen and false for tensor IO. Matching RTL preserves
  shape-derived `st` with `t_st=0` for control streams.
- Adapted the metadata codegen regression to validate unified tag, control-word
  width, file identity, and the explicit flag. It failed for the missing flag
  before implementation, then passed.
- Gave the imported PMU regression fixture a valid physical reader tile/shape,
  as required by unified address lowering.
- Preserved WIP chiplet packing logic and existing phase-buffer regressions.
- Regenerated the checked-in unified-address fixture, retaining the real scan
  program configurations and updating selector `t_st` expectations.

## Commands and results

Commands ran from the consolidated `hwsim/` directory. Cargo used an existing
local lockfile copied from the original checkout (ignored, not committed) and
`CARGO_TARGET_DIR=/private/tmp/elasticy-consolidation-cargo` to avoid modifying
the original checkout's build cache.

```sh
CARGO_TARGET_DIR=/private/tmp/elasticy-consolidation-cargo \
  cargo test --offline --locked --lib scalar_metadata_and_selector_masks_share_unified_codegen
CARGO_TARGET_DIR=/private/tmp/elasticy-consolidation-cargo \
  cargo test --offline --locked --test phase_boundary_buffering
```

The metadata regression passed (1 test); phase-boundary integration passed
(2 tests). Green logs:

- `/private/tmp/elasticy-compiler-test-green.log`
- `/private/tmp/elasticy-compiler-phase.log`

The built library test executable was then run serially with each of these
filters (equivalent to `cargo test --lib FILTER -- --test-threads=1`):

```text
pmu_internal
internal_pmu
unified_reader
linear_reader_preserves
static_reassemble_restores
data_repeat_ref
metadata_counter
mixed_scalar_tensor
crossing_into
chiplet
packed_codegen
codegen_config
unified_address_stream
```

All 92 distinct selected library tests passed. This includes 48 chiplet tests,
13 packed-codegen tests, and 8 configuration tests. Two existing opt-in tests
were ignored: the frozen-placement benchmark and shared-meta/CU BSV fixture.
Log: `/private/tmp/elasticy-compiler-focused.log`.

`git diff --check -- hwsim/` passed. Existing compiler warnings remain.

The initial `/private/tmp/elasticy-compiler-test.log` is the deliberately red
metadata-regression run; it is not the final result.

## Generated BSV integration

```sh
HWSIM_BSV_VERIFY=1 \
  /private/tmp/elasticy-consolidation-cargo/debug/deps/hwsim-eb83c9e3b3827eb9 \
  unified_address_stream --test-threads=1
```

Passed: 10 tests, including generated BSV compilation and actual Bluesim
fixture execution (351.63 seconds). Log: `/private/tmp/elasticy-compiler-bsv.log`.
The check compiles and executes the generated fixture against sibling RTL,
covering selector requests/payloads/boundaries, KV writes, nonsquare random
transposes, and EOF handling. It is not a whole-model equivalence proof.
