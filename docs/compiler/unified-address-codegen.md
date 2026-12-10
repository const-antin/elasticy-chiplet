# Unified BSV address stream code generation

The packed BSV generator emits `Tag_AddressStream` for Linear, Dynamic,
Random, KV and SelectGen readers and all writers. Compile-time literal sources
retain `Tag_AR_Const`; their value is now independent of the hardware Tile width.
The BSV collector is separate from the Rust simulator's legacy IOCfg collector.
Rust simulation retains its IOCfg representation, including explicit numeric-metadata
payload identity and shape-derived source boundaries.

## Units and stream shape

| Input | BSV lowering |
| --- | --- |
| Tensor physical tile | bits_per_beat = tile elements × BSV SizeOf(Scalar); bytes = ceil(bits/8) |
| Reader stride_tiled | Physical beat count × bytes per beat |
| Random base_addr_byte fields | Already bytes; never multiply or narrow through i32 |
| Random address payload | Logical tile index × physical beats per logical tile × bytes |
| KV row_offset and seq_len-1 | Logical tile counts × bytes per logical tile |
| KVWrite base_addr_byte / per_head_stride_byte | Already bytes |
| SelectGen file word | 128 bits / 16 bytes |
| MetadataGen file word | 32 bits / 4 bytes |

The width follows the selected BSV Parameters, not the Rust simulator's scalar
representation. The hex backend must supply fixed-width words of the configured
width. Evidence for control-file widths: `step_tl/src/sim/hwsim_ser.py` writes
selectors with `select_gen_hex_len` and metadata with `metadata_gen_hex_len`;
the supplied programs use 128/4 and 32/4 respectively.
`scripts/emit_dfsim_reader_hex.py` documents and emits the same formats.

`step_tl/dynamic_par/flashattn.py` passes `cache_row_offset_tiled` to BOTH
CacheReadAddrGen and CacheWriteAddrGen. Thus treating KVWrite row_offset as
bytes, or using position_stride=1, is incorrect for compiler-origin configs.
KVWrite emits explicit head/physical-row/physical-column axes, so each head
can consume multiple physical beats without a legacy write_advance_rank policy.
Its base and per-head stride retain their independently specified byte units.

The RandomOffChipLoad parser still constructs AddressReaderRef for the Rust
simulator. BSV-only origin/base fields retain its address semantics, including
through KV fusion. Indexed reference readers emit IndexedPulse starts, which
use the incoming payload as an address index while preserving the triggering
stream boundary at trigger_rank. Ordinary random readers retain Address starts;
actual LinearOffChipLoadRef nodes emit Pulse starts.

All shape/stride/ragged vectors are right-aligned and padded with inactive
leading axes to hardware rank 8. Existing graph singleton axes are retained.
Dynamic invocation placeholders specialize to one, matching the previous BSV
emitter; KV length control and ragged tables carry the runtime extents.
This does not add a general runtime symbolic-expression evaluator.
When a protobuf omits a singleton storage axis from out_shape (as the real
Python scan fixture does), only its redundant storage stride/ragged entry is
removed. The output token shape and two physical axes retain their positions.

Scalar SelectGen/MetadataGen keeps exactly its graph shape. A normal tensor
source gains its physical subtile axes. Those added axes have ZERO strides:
one logical file word is reused for all its physical beats, so expansion
does not require extra file entries or a fixed stop-token policy.
SelectGen and MetadataGen set scalar_metadata=True: their st follows the full
source shape, including its invocation axis, while t_st remains zero. Tensor
readers and writers set scalar_metadata=False. This explicit field distinguishes
control streams even when their beat widths coincide with tensor payloads.

The downtiler slices the final axis after any transpose and multiplies that
axis's stride by parallel_factor. The lane's byte base is therefore
par_offset × (final stride / parallel_factor) × bytes. Linear writers restore
the interleaved strides from their shape and parallel_factor because their
graph nodes do not store a stride vector.

Narrow transposed tensor beats are rejected explicitly: a full-tile hardware
transpose followed by a narrow mask would discard moved bits. Full physical
tile transposes remain supported.

Random reader scales retain the original storage rows/columns after downtiling.
A transposed read swaps the physical walk shape and its dense strides, in
addition to transposing each payload tile. For a 2x3 block this emits a 3x2
walk with tile offsets 0,3,1,4,2,5. A transposed random writer retains the 2x3
input walk but stores into a 3x2 layout, using strides [bytes, rows*bytes] and
offsets 0,2,4,1,3,5. The address-input scale remains six physical beats in both
cases. The Rust simulator's existing random-write transpose limitation is
unchanged; these layouts are verified using the generated BSV and actual core.

## Scheduler readiness

The emitted group's ready bit seeds scheduler allocation; it does not describe
whether every input is present. Only Self reads/literals (or another autonomous
source in the packed group) seed it. Pulse, Address and KV streams wait for a
producer request. Scheduler.bsv write_config enqueues initially ready groups;
handle_request stores an arriving request and enqueues an unallocated group
whose ready bit was false. Thus KVRead's false bit is intentional: its first
idx/seq_len request makes it schedulable, and the core then waits for the pair.

## Embedded ragged tables

Set the codegen pass's public `ragged_files` map, or supply a JSON map through
`HWSIM_RAGGED_FILES`, for example:

```sh
HWSIM_RAGGED_FILES='{"77":"/absolute/path/extents.hex"}' cargo run --bin pnr -- ...
```

The compiler reads 1..64 unsigned 32-bit hexadecimal values, embeds them in
`ragged_extents`, and fills unspecified entries with i+1. Zero extents and
0xffffffff are retained. Missing bindings, malformed words and overflow fail
generation. With no ragged file ID, Configs.bsv's i+1 defaults apply.
There is no hardware ragged-file loading in emitted configs.

## Reproduce verification

Run from this hwsim worktree. The original checkout is read-only input:

```sh
export HWSIM_STEP_PERF_IR=/Users/konstantinhossfeld/git/kunle/elasticy-integrated/hwsim/step_perf_ir
HWSIM_BSV_VERIFY=1 cargo test --offline --locked --lib unified_address_stream
cargo test --offline --locked --lib packed_codegen
cargo test --offline --locked --lib codegen_config
```

The first command compiles and executes the generated BSV fixture, not just
string assertions. Two actual mkAddressStream instances consume the emitted
SelectGen and KVWrite configs. It checks 12 selector request addresses (six
repetitions each of byte addresses 0 and 16), returned payloads and st/t_st,
all 24 KVWrite request addresses/data, and independently arriving control/data
EOFs. PASS requires both cores to finish with exact request and accepted-input
counts. Additional config checks cover a 40-bit byte base, metadata width/shape,
and an embedded unsigned ragged table.
The same cores are then reconfigured with nonsquare transposed random read/write
configs produced by the real downtiler from 32x48 logical tiles. Six actual
requests per direction verify the independent offset sequences above, a
single-element payload moving from column 1 to row 1, read stop tokens and EOFs.
Other regressions exercise protobuf parsing, actual transposed parallel
downtiling, dynamic placeholders and rejection of lossy narrow transposes.
The optional real scan invocation below passed: it generated four IO configs,
compiled them against the new schema and ran the numerical BSV checks.

`tests/bsv/UnifiedAddressFixture.bsv` is a checked-in generated fixture;
`HWSIM_PRINT_ADDRESS_FIXTURE=1` prints the current fixture between
BEGIN_ADDRESS_FIXTURE / END_ADDRESS_FIXTURE markers. The executable verification
writes its artifacts only under `target/unified-address-cargo-bsv`.
`LC_ALL=C` is needed by this macOS bsc installation for Unicode source comments.

Real tiny-linear program, through full parsing, downtiling, packing, placement
and packed code generation:

```sh
HWSIM_ANNEAL_ITERS=100 cargo run --offline --locked --bin pnr -- \
  --pb /Users/konstantinhossfeld/git/kunle/elasticy-integrated/example/out/tiny_linear_tp/step/tiny_linear.pb \
  --out-dir target/unified-tiny-linear
mkdir -p target/unified-address-bsv
LC_ALL=C bsc -u -sim -cpp \
  -bdir target/unified-address-bsv -simdir target/unified-address-bsv \
  -info-dir target/unified-address-bsv \
  -p '+:../elasticy/src:../elasticy/src/SCU:../elasticy/src/SMU:../elasticy/src/SCU/Groups:../elasticy/src/Misc:../elasticy/src/OffChip:target/unified-tiny-linear/graph' \
  target/unified-tiny-linear/graph/PackedConfigs.bsv
```

The real Python scan fixture requires hardware tile 4 (the pnr executable
currently fixes tile 16). The IO fixture harness accepts that program directly:

```sh
HWSIM_REAL_GRAPH=/Users/konstantinhossfeld/git/kunle/elasticy-integrated/hwsim/examples/scan_dynamic_ctr_max.pb \
HWSIM_REAL_GRAPH_TILE=4 HWSIM_BSV_VERIFY=1 \
cargo test --offline --locked --lib unified_address_stream -- --nocapture
```

The isolated worktree initially had no Cargo.lock and no initialized protobuf
submodule. Its local ignored Cargo.lock was copied from the original checkout,
and its target cache was cloned using macOS `cp -cR` (copy-on-write, not a
symlink). The build.rs override above reads the existing protobuf dependency
without initializing or modifying the original workspace. No new dependency
versions are required. Recreating this worktree requires the same lockfile.

## Verification limits

The larger tiny-decode program was attempted but aborted in Symbolica during
parsing: another unlicensed Symbolica instance was already running on the
machine. It did not reach codegen. No other process was stopped or modified.
Compiling the packed package proves schema/type compatibility, not whole-model
numerical equivalence. The generated-config/core fixture covers the two streams
above; group/wrapper scheduling and whole-model behavior require integration
tests beyond that fixture.
