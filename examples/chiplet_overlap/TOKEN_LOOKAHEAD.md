# PMU token lookahead

`mkSynthBSV_PMU` now owns a **64-entry token-output FIFO per PMU**. It accepts
references from the memory core independently of the routed token consumer.
This lets the core continue storing complete chunks while small downstream
FIFOs are blocked. The change is shared by the cache and linked-storage
wrappers; the regression runner now selects the regular `BSV_PMU` backend.

The queue stores `PMUTokenDescriptor`, not `ChannelMessageBits`. In the current
build this is **96 bits per entry**, versus 1,058 bits for a channel message:
**768 bytes** of payload for 64 entries, versus 8,464 bytes (FIFO control is
additional). References retain all 64 address bits plus the deallocation flag;
shuffle selectors use a 7-bit bucket index instead of a tile-width one-hot
mask. Two kind bits, both stop levels and the complete port ID are retained.
End shares the same ordered queue. The boundary reconstructs the original
channel message when emitting a descriptor. Unexpected token kinds or malformed
shuffle masks fail simulation instead of silently losing payload bits.

This is descriptor storage, not additional weight storage. The queue is
local to each PMU and independent of fabric dimensions, DAM count, and physical
link connection tables. The 20-connections-per-link bound is unchanged.

## Bounds and lifetime

- Default depth is 64. Override at BSC build time with
  `-D PMU_TOKEN_LOOKAHEAD=128`, for example. Use a positive depth and a separate
  build directory when changing it.
- End uses the same FIFO as references, preserving order. A full queue
  backpressures the memory core rather than dropping or overwriting a token.
- Storage-limit admission is unchanged. Capturing a descriptor does not refund
  its stored data; the existing final deallocating-read rules still own refunds.
  A configuration with `storage_limit=2` therefore does not suddenly hold 64
  weight vectors. Both data capacity and descriptor capacity must permit the
  intended prefetch distance.
- `streams_empty` includes the queue, and `configure` waits for it to drain.
  The enclosing RMU/group still requires its input and output End retirements
  and transport completion before advancing configurations. No queue clearing
  is used to discard live descriptors.
- The queue is registered, adding one cycle on an otherwise unstalled outgoing
  token path. Data input, data output and token input remain unbuffered at this
  boundary. Additional lookahead trades local descriptor storage for a later
  backpressure point; it does not remove finite-capacity limits.

The memory core still has its existing pending-reference slot. In the directed
single-tile-per-chunk test, a blocked token output therefore allows **65
complete chunks** at depth 64, versus **3 chunks** at depth 2. With storage
limited to four chunks, the depth-64 test stops at exactly four despite the
available descriptor space.

## Run the hardware regressions

```sh
python3 scripts/run_pmu_token_lookahead.py --bsc /path/to/bsc
```

BSC and Icarus are required. Logs and `report.json` are written beneath
`examples/chiplet_overlap/out/token_lookahead_regular/`. The directed fixture uses the
real synthesized PMU boundary and regular linked-storage PMU, without a cache/L2 stub. It checks:

1. Compact descriptor round trips cover every shuffle bucket, references with
   high address bits and both deallocation flags, both stop levels, port IDs,
   and End. Invalid masks and unsupported data kinds must be rejected.
2. Fully blocked token output: fill the descriptor queue, verify a stable input
   plateau, then drain through a two-entry return FIFO with intermittent token
   and data backpressure. Every replayed value, order and count is checked.
3. A four-chunk storage limit: ensure early descriptor capture never refunds
   capacity before replay.
4. A short stream: queue all references plus End before permitting any token
   output, then check exact End ordering and data completion.
5. Reconfiguration attempts while tokens are pending must be rejected. Each
   scenario then completes, reconfigures legally and runs a second epoch with
   different data to detect stale descriptors or premature reset.
6. Existing RMU regressions cover internal self-loop retirement, stalled
   retirement, repeated replay and passthrough feedback. The runner adapts only that fixture's BDPI process-exit
   hooks to native RTL exits for Icarus; stimuli and assertions are unchanged.

The regular-PMU [double-double buffering proof](DOUBLE_BUFFER.md) also executes
compact descriptor round trips in Bluesim and verifies ten kernels across five
B configurations, while retaining A references. Its 53,342-cycle overlapped run
has no missed deadlines. The speculative allocation/reconfiguration scheduling
cycle is fixed by suppressing `prefetch_next_set` during reconfiguration.

All **11 regular-PMU RTL cases pass**: the descriptor round-trip test,
saturation/capacity/queued-End checks at depths 64 and 2 (two configurations
each), and four existing retirement/repeat/passthrough regressions. Results are
in `out/token_lookahead_regular/report.json`. Depth 64 accepts 65 chunks with
unrestricted storage, or exactly four with a four-chunk limit; depth 2 accepts
three. All cases drain and complete without failure diagnostics.

Historical cache-backend qualification logs remain under `out/compact_tokens/`
and `out/compact_tokens_bluesim_fix/`; they are separate from the regular-PMU
runs and are not evidence for this backend.

Additional accumulator probes are not counted as passing regressions:
`PMUAccumForceDrainTest` emits eight tiles instead of four with both this queue
and an isolated build of the unchanged `HEAD` synthesized wrapper. Its logs
are saved under `depth-64/` and `baseline/` respectively. The older
`PMUAccumMultiGroupTest` does not typecheck against current message/scalar types.
Neither fixture was altered to hide those failures. These existing issues limit
accumulator qualification independently of the input-prefetch result.
