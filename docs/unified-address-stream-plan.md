# Unified BSV address streams

Approved scope: replace the separate BSV linear, triggered, indexed, KV,
selector and metadata read/write engines with one address stream engine;
update the Bluespec compiler to emit that configuration for every relevant
node. Work lives in the isolated elasticy and hwsim worktrees.

The engine emits raw Tile payloads and derives boundaries from configured
shape. Base and strides are byte addresses; bits_per_beat controls transfer
width. A tagged direction specifies the required output or write-data port.
A tagged start description names only the controls used by self-started,
pulse, indexed or KV requests. Unused wrapper selectors remain Invalid.
File access belongs to a simulation backend; an explicit request/response
interface permits connection to the future RDA.

Implementation and verification:

- [x] Shared shape/address/token walker and reader/writer request lifecycle.
- [x] Preserve ragged extents, transpose and KV physical-beat boundaries.
- [x] Independent wrapper forwarding and acknowledgement, selected ports only.
- [x] File simulation backend with addressed reads/writes and raw payloads.
- [x] Replace legacy child implementations with thin configuration adapters.
- [x] Compiler lowering for linear, dynamic, indexed, KV, SelectGen and writers.
- [x] BSV address/data/token/backpressure/end tests and unused-port routing tests.
- [x] Compiler regressions and compilation of actual emitted BSV configurations.

Baseline: mkKvReadFoldedAThrottledTest compiled and passed in the isolated
BSV worktree (48 physical beats, one End). The rewrite must additionally test
addresses and payloads: old synthetic readers alone cannot establish those.

Verified on 2026-09-09:

- Core: 16 tops (9 positive suites, 7 expected protocol/configuration rejections).
- Wrapper/backend: optional routing, delayed/simultaneous credits, no-credit
  literals, addressed file writes, 128-bit selectors and legacy ragged files.
- Existing throttled KV regression: 48 physical beats and one End.
- Actual IO-group scheduler: applies config and services external request/response;
  configuration is not starved by the always-enabled credit snapshot.
- Hardware-facing IO wrapper: Verilog emitted with SYNTHESIS, memory ports
  retained, no file-backend calls. System and chiplet reexports type-checked.
- Rust filters: unified_address_stream 8/8, packed_codegen 10/10,
  codegen_config 6/6. Generated BSV runs actual cores for selector reuse,
  multi-beat KV writes and nonsquare random read/write transposes.

Boundaries: one outstanding read; the RDA memory controller remains external.
Narrow transposed beats are explicitly rejected (their in-beat dimensions are
not encoded in this configuration). Legacy KVWrite omits physical shape, so
exact multi-beat cache layouts use the compiler-emitted unified configuration.
Whole-system elaboration and full-model numerical equivalence are not claimed.
Reproduction commands live in elasticy/docs/address-stream.md and
hwsim/docs/unified-address-codegen.md. The original checkout is left untouched;
the superproject and both nested repository worktrees retain the feature branch.
