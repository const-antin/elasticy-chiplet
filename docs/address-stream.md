# Unified address streams

`Tag_AddressStream` configures the shared `mkAddressStream` engine. The IO
wrapper instantiates one memory stream engine, plus the literal source.
Legacy reader/writer constructor names are thin configuration adapters.

`shape` describes the emitted/consumed beat stream, dimension 7 fastest.
Zero entries are inactive axes; an all-zero shape describes one scalar beat.
Singleton axes are retained because they contribute stop ranks. `stride` and
`base` are 64-bit byte offsets. `bits_per_beat` is the useful payload width,
bounded by `SizeOf#(Tile)`. Payload interpretation belongs to the consumer.
Selectors and metadata use the same address and boundary logic as tensors.

`direction` is tagged `Read {output_idx}` or `Write {input_idx}`. `start` is:

| Start | Controls | Address behavior |
| --- | --- | --- |
| Self | None | One configured walk from base |
| Pulse | Input and trigger rank | A walk per qualifying boundary |
| IndexedPulse | Address input, scale and trigger rank | A walk from base + input * scale per qualifying boundary, with the input stops merged like Pulse |
| Address | Address input and scale | Walk from base + input * scale |
| KV | Index/length inputs, row/position strides | Length walks, or just the last position for append |

`decodeIOUnitIndices` derives only those ports present in the selected tags.
The wrapper keeps other selectors Invalid, checks stream ownership, and
passes unrelated traffic onward. Write data and controls have independent
rules. Configuration rejects overlapping logical input ports.

Ragged extents are a configured 64-entry table indexed by the preceding axis.
Compiler output embeds the table. `write_advance_rank` is a compatibility
option for old KV writer configurations that specify logical heads without
the physical beat shape. New compiler output supplies the complete shape.

## Memory connection

Instantiate `mkReconfigurableIOUnitRDA` to connect memory. Its `request` Get
interface provides `{address, bits, data, write}`; its `response` Put accepts
raw Tile data for reads. Grants are reserved until a request is accepted,
including when memory applies backpressure. Counted reservations preserve
delayed grants, simultaneous grant/consumption, and credits across stream
reconfiguration. Responses, end tokens and config-literal sources do not
require memory credits. The initial implementation permits one
outstanding read and holds the response under downstream backpressure.
Writes commit when the memory interface accepts their request. Reconfiguration
waits for an outstanding read response, avoiding stale response reassignment.

The IO group also exposes `memory_requests` and `memory_responses` for the
memory connection. `ModernHeteroSystem` re-exports them as vectors indexed
by IO group; `MultiChipSystem` and `ChipletSystem` add an outer chip index
`cy * CHIPS_X + cx`. These are attachment points for an external memory
implementation, not a newly implemented RDA memory controller.
`SYNTHESIS` or `ADDRESS_STREAM_EXTERNAL_MEMORY` selects
external memory. Without either define, `mkReconfigurableIOUnit` attaches a
file backend for simulation. Each file contains fixed-width hex words, one per LF-terminated
line; its word width is the configured beat width rounded up to hex digits.
Byte addresses index those words. Writes replace the addressed word and
preserve adjacent words. This adapter navigates files sequentially because
Bluesim has no fseek support; it is functional, not a memory latency model.
Use the RDA constructor for hardware memory integration.

## Verification

The core suite is `bash test/SCU/elements/run_address_stream_tests.sh`.
Wrapper and file-backend tests can be run with
`bash test/SCU/elements/run_unified_io_tests.sh`, or the normal Makefile with
`TOPFILE=test/SCU/elements/UnifiedIOWrapperTest.bsv TOPMODULE=mkUnifiedIOWrapperTest`
and `TOPFILE=test/SCU/elements/AddressStreamFileTest.bsv TOPMODULE=mkAddressStreamFileTest`.
Run `b_compile_mono b_link b_sim` and require the explicit PASS marker: Bluesim
can return exit status zero even after a BSV fatal diagnostic.

`UnifiedIOLiteralTest` checks count/EOF without any memory grants, and
`UnifiedIOCreditTest` checks delayed grants and simultaneous consumption.
For external-memory RTL elaboration:

```sh
make TOPFILE=test/SCU/elements/UnifiedIOHardwareTest.bsv \
  TOPMODULE=mkUnifiedIOHardwareTest \
  BSC_VERILOG_FLAGS='-D SYNTHESIS -cpp -Xcpp -Wno-invalid-pp-token -aggressive-conditions' \
  v_compile
```

The actual IO-group scheduler and external memory request/response smoke test:

```sh
make TOPFILE=test/SCU/Groups/UnifiedIOGroupMemoryTest.bsv \
  TOPMODULE=mkUnifiedIOGroupMemoryTest \
  BSC_DEFS='-D ADDRESS_STREAM_EXTERNAL_MEMORY' b_compile_mono b_link b_sim
```

It requires `PASS UnifiedIOGroup`; also reject any compiler warning that
`apply_scheduler_config` can never fire. Configuration must preempt the
always-enabled credit snapshot, otherwise the group never starts a stream.


## Throughput and flow control

Readers and writers can sustain one transfer per cycle when memory, credits,
and downstream capacity permit it. The address walk advances when a request
is accepted. Reads queue the corresponding stop metadata and preserve memory
response order, so request issue, response acceptance, and output delivery can
overlap. A new controlled walk may start in the same cycle as the previous
walk issues its last beat, including single-beat pulse/address/KV commands.

Eight response slots bound accepted but not yet acknowledged reads. Each read
reserves a slot at issue and releases it at output acknowledgement. This also
allows outstanding responses to drain during reconfiguration while buffered
output is cancelled. The ordinary scheduler still reconfigures after stream
completion. Read and write credit demand refill before depletion; grants are
charged at request acceptance and unused grants survive reconfiguration.

The file adapter pipelines its mock-memory response path. Real file navigation
retains its sequential file-service latency. Throughput regressions and
backpressure/cancellation tests are in `sim/dam/tests/io_credit`.
