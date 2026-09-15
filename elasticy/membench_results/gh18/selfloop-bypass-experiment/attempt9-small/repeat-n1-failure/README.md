Small sweep69199 exited1: repeat N1 limit2 expected128 outputs, got136.
First payload divergence is output1/cycle663: uninitialized-pattern value instead
of0. Value0 appears5 times; seven uninitialized values account for the other
extras. Thus this is not merely a duplicate End or a throughput-only issue.
All16 retile +22baseline +22accum_chunk +22accum_group +3repeat points saved PASS
(85total), but104-case coverage is incomplete. No active jobs.

Hypothesis for next focused test: same-cycle store-token acceptance also precedes
single-tile NEXT_NONE metadata commit. Inspect first ISSUE/RSP versus
NK_NONE_EMIT_ON. An option is exposing only registered store tokens while retaining
transparent read-side continuation tokens. token_out.dataout and do_ack_token_out
must use the same priority snapshot; changing only one would acknowledge the wrong
slot when store and read tokens overlap. Root source remains unchanged.
