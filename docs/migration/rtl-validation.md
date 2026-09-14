# RTL reconciliation and validation

General RTL source: `codex/dam-bluesim-backend`,
`8741d0e6e042866235c2b4a23b541d7a32d86f0a`.
Verified memory source: `732ef6b3f09342104af4b415b3179a07c4dacb37`.

## Exact verified overlay

These three files are copied byte-for-byte from the verified source:

- `elasticy/src/SMU/BSV_PMU.bsv`
- `elasticy/src/SMU/PMUTypes.bsv`
- `elasticy/src/SCU/elements/ReconfigurableMemoryUnit.bsv`

The overlay includes the complete verified implementation of accumulation,
retile, read issue/retirement, reference replay, token-port reuse, passthrough,
late End, local and remote storage, and remote chain termination. PMUTypes'
`next_issued` and `MsgReqLoad.frame_limit` fields accompany the implementation.
The verified source excludes PR #31 virtual accumulation and PR #34 accumulator
residency. `elasticy/docs/pmu-remote-chain-termination.md` is retained verbatim,
including its exclusions and limits on the historical measurements.

Changed/new PMU tests from the verified source, its small PMU fabric, benchmark
program templates, `membench.md`, `membench.py` and `test_membench.py` are included.
Large historical benchmark-result directories are not required for the source
overlay and were not copied. The benchmark's accumulation-width reader is
adapted to recognize DAM's default `SIM_SCALAR_BITS` and `SizeOf#(Scalar)`.
It describes a normal full-fabric simulator built with the source default;
a separately overridden DAM node build is not a benchmark simulator.

## Preserved DAM architecture

The DAM backend, relocation interfaces, single-lane fabric, configurable scalar
width, shared meta datapath, operator placement, and unified AddressStream IO
remain in place. Handshake, Scheduler, System, group wrappers, Types and
Parameters files were not replaced with the older verified implementations.
In particular, replacing those files would remove `set_location`, revert the
fabric architecture or disable configurable scalar widths.

## Boundary compatibility

Three small operator files are copied from the verified source:
`BinaryMap.bsv`, `HwSimCounter.bsv`, and `Partition.bsv`.
Their relevant changes preserve Scan logical boundaries through BinaryMap,
configure FlatMapCounter for per-trigger counts, and independently latch both
Partition End inputs. Their legacy regressions exercise these operators;
they do not by themselves certify every route through the separate shared
meta datapath.

Unified IO receives targeted adaptations:

- `AddressStreamStart.IndexedPulse {input_idx, scale, trigger_rank}` combines
  index-scaled addressing with Pulse's trigger filtering and physical/logical
  stop merging. This is the RTL counterpart of compiler fix `61451e0`.
- `AddressStreamCfg.scalar_metadata`, default False, suppresses logical tensor
  stops for scalar control metadata. Both legacy metadata normalizers and the
  corresponding compiler emissions set it True. Ordinary tensor reads retain
  their logical stops; no payload-width heuristic is used.
- Generic `Tag_AddressStream` metadata retains the caller's physical shape
  stops. Legacy `Tag_SelectGen` likewise derives physical stops from shape.
  Legacy `Tag_MetaDataGen` instead normalizes its flat table length to `[N,1,1]`
  to retain verified physical stops 2/nonfinal and 3/final, irrespective of the
  legacy configuration's rank. All these metadata paths emit logical stop 0.
- `AR_Const` count zero means one literal followed by End, matching verified
  RTL and the compiler's existing minimum-one convention.

The new configuration field and union member change packed configuration
encoding. Compiler fixtures and instructions must be regenerated with matching
RTL; old `instructions.hex` files do not establish compatibility. The generated
compiler fixture separately compiles against the sibling RTL configuration ABI.
The compiler validation completed 10 unified-address checks, including execution
of the generated BSV fixture against the actual cores. Packed sizes are derived
from `SizeOf#(Reconfigurable_Any_Config)` / `MaxReconfigFragments`, so no manual
bit-width constant was changed.

## Regression evidence

Commands were run from `elasticy/`. Standalone BSV tests use:

```sh
make TOPFILE=<test path> TOPMODULE=<module> b_compile_mono b_link b_sim
```

The five focused checks can be rerun with
`bash test/SCU/elements/run_verified_boundary_tests.sh` (syntax checked).

Each successful BSV result requires its explicit PASS/TEST SUCCESS marker.
Bluesim `$fatal` can return shell status zero, so shell success alone was not
used as evidence. Existing compiler scheduling warnings are present.

| Check | Observed before adaptation | Result and log |
| --- | --- | --- |
| BinaryMapLogicalBoundaryTest | `t_st=1 expected=2` | PASS scan/strict zip/side-stream/backpressure/End; `/private/tmp/rtl-binary-green.log` |
| FlatMapCounterTest | stalled at 0 of 9 outputs | TEST SUCCESS: 9 outputs across counts 3,2,4; `/private/tmp/rtl-counter-green.log` |
| UnifiedIOLiteralTest | zero count emitted End before singleton | PASS count 2 and count 0 plus no-credit/End behavior; `/private/tmp/rtl-literal-green.log` |
| IndexedPulse and scalar metadata | missing constructor/field, then actual boundary checks | PASS indexed scaling/filtering/stops/backpressure/End before legacy-normalizer extension; `/private/tmp/rtl-boundary-green.log` |
| Legacy metadata physical stops | `FAIL metadata first boundary` | PASS indexed addressing and legacy metadata under backpressure; `/private/tmp/rtl-metadata-green.log` |
| StreamEndIsolationTest | writer completed, Partition timed out | PASS skewed writer Ends and concurrent Partition Ends; `/private/tmp/rtl-end-green.log` |
| Benchmark harness | source width parser rejected DAM declarations | 32 tests pass; `/private/tmp/rtl-membench-tests.log` |
| Existing AddressStream suite | compatibility regression suite | 16/16 pass (9 positive cases and 7 expected rejection cases), exit 0; `/private/tmp/rtl-address-suite.log` |

`AddressStreamVerifiedBoundaryTest.bsv` now tests the combined indexed path and
legacy metadata behavior. Compiler-generated fixture tests cover generic
metadata with its actual generated shape. The existing 16-case AddressStream
suite passed all 16 cases, covering addressing modes, shape/ragged walks,
backpressure, End, and intentional invalid-protocol rejection. It was run with
`bash test/SCU/elements/run_address_stream_tests.sh`. Detailed per-case build
and simulator logs are in
`/var/folders/cx/_5726h3s7157jgtb6cpl83wm0000gn/T/addressstream-tests.rnO1Rc/`.
The five focused modules plus these 16 cases give 21 passing RTL test modules;
the 32 Python harness tests and separately reported compiler checks are additional.

This consolidation preserves the verified PMU source, not full-system cycle
identity: DAM's different fabric and unified IO implementation require fresh
integration measurements. Historical FlashDecode timing and throughput numbers
in the imported verified document remain historical provenance.
