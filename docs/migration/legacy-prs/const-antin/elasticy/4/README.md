# Historical pull request: const-antin/elasticy #4

<pre>Decouple producer output / consumer input ports in the VC interconnect</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/4

Author: const-antin  
State: merged  
Created: 2026-07-16T16:09:46Z  
Updated: 2026-07-16T16:33:12Z  
Closed: 2026-07-16T16:33:12Z  
Merged: 2026-07-16T16:33:12Z

## Description

<pre>## What &amp; why

Removes the restriction that a producer's output port `i` could only reach a consumer's input port with the **same index** `i`. A producer output port can now feed **any** consumer input port `j`, chosen independently, with per-connection flow control. This lets one unit drive e.g. `(s1, p0)` and `(s2, p0)` concurrently from two different output ports.

## Basis (heads up)

This branch is built on the **multichip merge** the work was requested to sit on (`3e86c68` "Add multi-chip simulation support", incl. `e173cbe` "Route handshake requests/responses over the VC interconnect" and `89603ef` "Embed target location in configs"). `main` does not yet contain that work, so this PR **includes the multichip merge** plus the decoupling feature on top. Retarget to `multichip-example` if you'd rather land the basis separately.

## How it works

Split the virtual channel's conflated role:
- `vc` = **source output port `i`** — owns the source-side credit counter + mesh buffer lane (unchanged).
- new `eject_port` = **destination input port `j`** (= target `GlobalPortID.pid`) — governs which ext-port a flit is ejected on at its destination.

Routers eject by `eject_port` instead of by `vc` (`mkVCRouter4.route_to_ext_*` now scan all VC buffers for `gE(flit) &amp;&amp; eject_port == k`). Credits return to port `i` by stamping the returning credit's `eject_port` with the incoming data flit's `vc`. The compiler validator's same-port rule (`check_ports`) is removed; its dataflow safety net (`check_unit_inputs`, which seeds consumer ports by target `pid`) is kept.

The BSV control/data logic already keyed on the target gpid end-to-end, so the change is localized to the interconnect + the validator.

## Files
- `src/Interconnect/InterconnectTypes.bsv` — `VCFlit.eject_port` field.
- `src/Interconnect/VCInterconnect.bsv` — stamp `eject_port` (data = `id.pid`, credit = source `vc`); rewrite the four `route_to_ext_*` rules to eject by `eject_port`.
- `res/validate_program.py` — remove `check_ports`.
- `test/Interconnect/VCEjectPortTest.bsv` (new) — decouple + credit-return tests.
- `test/Interconnect/VCInterconnectTest.bsv` — MultiVC/MultiDirection updated to pid-based ejection.
- `test/Interconnect/SwitchBox{,Full}Test.bsv` — `eject_port` added to bare `VCFlit` literals.

## Verification (all pass)
- **Decouple** (`VCEjectPortDecoupleTest`): inject source port 1, target pid 0 → ejects on dest port 0. RED confirmed (old code ejects on port 1).
- **Credit** (`VCEjectPortCreditTest`): 16 flits (&gt; 12 credits) on a decoupled connection all delivered → credit returns to the correct source port.
- **Regression (j==i preserved):** SimpleRouting, Throughput, Backpressure (20 flits in order), MultiVC (5+5), MultiDirection (4×10), SwitchBox ×2.
- **End-to-end:** full multichip program (`mkMultiChipSystemTest`) runs to completion (`all_finished()` → "MultiChip test complete") over the rewritten interconnect.

## Follow-ups (non-blocking; from the final review)
- Prefer `truncate(pack(cm.id.pid))` for `eject_port` (width robustness if system port counts ever exceed compute port counts — fails loud today, doesn't miscompile).
- Ejection is **functional**, not cycle-bit-identical: inter-direction scan priority changed `L,R,T,B,E` → `T,B,L,R,E` (benign; intra-stream FIFO order preserved).
- Dead `port_idx` in `validate_program.py` (only `check_ports` read it).
- Add an end-to-end **j!=i** full-program test (defense-in-depth; the response path was traced sound via the bridge's `requester_port` redispatch, so the residual risk is low).
- Compile-time: the widened ejection rules raise bsc scheduling time ~3–4× on a 2×2 test; bounded by the `(* synthesize *)` router boundaries (full multichip built in ~15 min).

## Out of scope (pre-existing at the merge base, not this feature)
- `test/Interconnect/IOtoICThroughputTest.bsv` fails to compile (old `GlobalPortID` config targets).
- Single-chip `test/Programs/Overlap.bsv` fails validation (stale coords).

🤖 Generated with [Claude Code](https://claude.com/claude-code)
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-07-16T16:33:12Z — const-antin — merged

- 2026-07-16T16:33:12Z — const-antin — closed

## Raw data and patches

- [comments.json](comments.json)
- [commits.json](commits.json)
- [events.json](events.json)
- [files.json](files.json)
- [patch-provenance.json](patch-provenance.json)
- [pull.json](pull.json)
- [review-comments.json](review-comments.json)
- [reviews.json](reviews.json)
- [source.diff](source.diff)
- [source.patch](source.patch)


`source.diff` is a binary-capable, full-index merge-base-to-head diff. `source.patch` contains commit patches for the same range. `patch-provenance.json` records exact source SHAs. Original JSON preserves additional metadata.

## Detailed timeline

- 2026-06-19T18:06:05Z — Konstantin Hoßfeld — committed
- 2026-06-19T19:13:25Z — Konstantin Hoßfeld — committed
- 2026-06-19T20:33:25Z — Konstantin Hoßfeld — committed
- 2026-07-15T21:56:04Z — Konstantin Hoßfeld — committed
- 2026-07-15T22:26:32Z — Konstantin Hoßfeld — committed
- 2026-07-15T22:39:14Z — Konstantin Hoßfeld — committed
- 2026-07-15T23:07:45Z — Konstantin Hoßfeld — committed
- 2026-07-15T23:21:26Z — Konstantin Hoßfeld — committed
- 2026-07-16T00:21:07Z — Konstantin Hoßfeld — committed
- 2026-07-16T05:22:53Z — Konstantin Hoßfeld — committed
- 2026-07-16T05:39:59Z — Konstantin Hoßfeld — committed
- 2026-07-16T15:54:41Z — Konstantin Hoßfeld — committed
- 2026-07-16T16:33:12Z — const-antin — merged
- 2026-07-16T16:33:12Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
