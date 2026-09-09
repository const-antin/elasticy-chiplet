# Decode early exit: verified diagnosis, 2026-09-08

The earlier attribution to StepDeparallelize/TiledReshape was unsupported and
incorrect. Both BSV and DFSIM StepDeparallelize clip st to min(st, rank).

## Reproduction and terminating call

The saved `elasticy/build/bin/chiplet_decode_n3/mkChipletSystemTest_b_sim.so`
was run from `example/out/tiny_decode_chiplet_n3/step` under LLDB, breaking on
`bk_finish_now`. It stopped immediately after the cycle-910 trace with status 3.
A separate library linked from the same objects without stripping resolved:

    bk_finish_now
    dollar_fatal
    MOD_mkReconfigurableMATMUL_0PRE_0POST::RL_mmu1_binarymap_compute
    schedule_part_21

A separate diagnostic object added a print and state dump immediately before
that fatal call (no change to its condition or stream behavior):

    DECODE_FATAL parent=sys_chips_1 instance=matmul_units_4 st0=5 st1=6 time=9110

This is physical location (10,3), packed group 31, corresponding to DFSIM Map
node 43 (MatmulT). BinaryMap.bsv compares the two st values and calls
`$fatal(-1)` on mismatch. Its diagnostic prints are disabled by DEBUG_BINARYMAP.
The Bluesim Tcl launcher ultimately exits 0, so its process status does not
validate graph completion.

## Traced origin

The inputs are channels 370 and 373 from buffered repeat units at (10,2) and
(9,3). The original baseline trace records their last data arrivals as st=5
and st=6 respectively. The saved DFSIM trace maps these channels to DAM channels
554 and 737; each emits one data tile with st=5, then End.

The (9,3) input comes from KvCacheRead at (7,3), via Broadcast (channel 344).
Hardware emits 16 tiles here, closing at st=5; DFSIM emits one, closing at st=4.
The buffered repeat adds one level in both implementations.

Two SelectGen implementation defects explain these differences:

1. `ReconfigurableIOUnit.bsv:2104` hardcodes `last ? 3 : 2` instead of
   deriving stops from tensor_shape. The index SelectGen has shape [1,1];
   hardware emits 3, then Flatten(rank=2) yields 2. DFSIM emits 2, then
   Flatten yields 1. KvCacheRead adds one ragged-loop level and two burst
   dimensions: hardware 2+1+2=5, DFSIM 1+1+2=4. The following repeat yields
   hardware 6 versus DFSIM 5, causing the observed BinaryMap assertion.
2. `scanHex128` at line 2041 reads exactly 32 characters, decoding any non-hex
   character as zero. The generated `23.hex` contains `00000001` followed by
   newline. The newline shifts 1 to 0x10. The existing hardware trace confirms
   the resulting sequence-length payload 16; DFSIM channel 695 contains 1.
   DFSIM loads SelectGen through the shape-aware LinearAddressReader.

There is no evidence here of a missing deparallelize clip or of a reshape
failure. Fixing the metadata reader and its shape-derived stop generation is
required before treating decode timing as meaningful. No production source
behavior was changed during this diagnosis; simulator copies and diagnostic
logs were generated separately.

Local diagnostic artifacts: `/tmp/chiplet-exit-debug.log`,
`/tmp/chiplet-exit-symbols.log`, `/tmp/chiplet-mmu-diagnostic.log`.
The original baseline and saved DFSIM traces remain in the example output tree.

## Fresh reproduction and isolated parser experiment

After completing the square-GEMM sweep, the N3 executable, its shared library,
instructions, PackedConfigs, and original reader inputs were verified against
`chiplet_baseline2/manifest.json`. A private replay under
`example/out/tiny_decode_chiplet_n3/debug_recheck_selectgen/results/00/`
again ended after cycle 910 without completion. Its log is byte-identical to
the original baseline log (SHA-256
`1b164c2db2269f6eb67bb86f73625318315381d1e7ce38ccb8a98507f0cd1f0c`).

A second private run changed only `23.hex` from eight hex digits to 32 hex
digits, preserving its numeric value 1. No source, executable, instructions,
or graph was changed. At physical link (10,7)->(10,8), the payload changed
from 0x10 to 0x1, directly confirming the short-line parser bug. The final
matmul input tiles still arrived with st=6 from (9,3) and st=5 from (10,2),
and the run again ended without completion. Thus padding the input file is
not a sufficient fix and is retained only as a diagnostic experiment.
Artifacts are in `debug_recheck_selectgen/padded_results/00/`; the modified
fixture is confined to `debug_recheck_selectgen/padded_sequence/23.hex`.

The local branch history includes `faebb25` ("Fix stop token emission of
selectgen"), but that commit is already incorporated. It merely changed
hardcoded stops from 4/3 to 3/2; it does not derive stops from shape or fix
the hex parser. The existing SelectGen unit test checks receipt of 64 messages
but does not assert their payloads or stop levels, explaining why these
contracts are not covered by that test.

## Why metadata repair alone was insufficient

After correcting metadata values and stop levels in a private generated model,
the matmul assertion disappeared, but the graph still failed to terminate.
Partition's two End handlers write the same received-End register. The generated
schedule prioritizes `handle_data_end_token` over `handle_selector_end_token`,
while the data handler is enabled by any present data input, not exclusively an
End. A held input can therefore starve the selector handler. The selector End
is never recorded, so the terminal broadcast never starts.

A second handshake issue remains after recording both Ends: selector acceptance
at positive hold rank depends on a data boundary pulse. That pulse is absent
during End handling. The temporary model combined both End observations in the
prioritized handler and acknowledged the selector End after terminal broadcast.
The formerly missing tensor Ends then reached the append nodes and shutdown
completed. A production repair must provide atomic observation of simultaneous
Ends and a terminal acknowledgment path independent of data boundary pulses,
with tests for both arrival orders, simultaneous arrival and backpressure.

## Other exposed contracts and required follow-up

- Metadata stop generation must follow tensor shape, including singleton
  dimensions and intermediate batch boundaries. For [16], emit fifteen st=0
  values then st=1; for [16,1], fifteen st=1 values then st=2.
- The metadata hex reader must handle short lines and line endings without
  shifting values, or the producer/consumer must enforce a consistent word width.
  The private run padded every word to 32 digits.
- File routing truncates IDs to seven bits. Output ID 147 consequently writes
  `19.hex`. It did not collide with a reader in this experiment, but production
  routing must preserve IDs or reject aliases explicitly.
- Completion checks must require the explicit completion marker and fresh,
  correctly sized output files; a zero launcher exit code alone is insufficient.

The successful smoke run (1,313 cycles) and larger B16/S2048/D128 run (12,404
cycles) used these temporary generated-model repairs. They are experimental
measurements, not evidence that the committed production BSV is fixed. All
generated patches and patched binaries are excluded from the PR at the user's
request. This document records the diagnosis so the flow can be repaired later.
