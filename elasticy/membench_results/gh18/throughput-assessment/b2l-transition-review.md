# Resident B2L transition review

The current implementation waits for the final subblock output to retire in
`do_ack` before publishing `rg_par_pending_token` for the next chunk column.
`phase8_accept_token` or `phase8_consume_lookahead` subsequently resets the row
and tile counters and installs the next load request. This places a token
round trip and load startup after the last output of each subblock.

A direct jump from retirement to the next load is not a local substitution:
`token_out` emits a deallocating reference, gives store tokens priority, and
its RMU consumer refunds reference credit upon token retirement. It also
participates in internal repeats, repeat-section snapshots, and final end
ordering. Bypassing it without preserving those effects changes the protocol.

The next experiment should retain the token handshake and overlap only next
subblock load preparation with that handshake. A prepared response must not
become visible until the token is accepted. Keep the current implementation as
the control and use a separate source copy. Start with resident B2L N32, exact
payload/stop/count/End checks, then downstream backpressure and repeat-section
checks. Compare first-to-last output timing and transition gap histograms.
Only broaden to distributed cases after those pass.

Relevant current source: BSV_PMU.bsv do_ack (around line 3559),
phase8_accept_token (2156), phase8_consume_lookahead (2394),
do_ack_token_out (3873), token_out (3997); ReconfigurableMemoryUnit.bsv
retire_self_loop_token and refund_consumed_ref.

This is a source-path analysis, not a measured optimization or proof that the
five-cycle gaps can all be removed. No production source was changed.
