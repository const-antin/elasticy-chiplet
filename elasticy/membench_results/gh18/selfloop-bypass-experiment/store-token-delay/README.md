# Store-token visibility timing

Trace: store/token accept6570, first ISSUE and NK_NONE_EMIT_ON6580,
response6590 still has nk2 (continuation), leading to unwritten cells.
Focused32 one-tile chunks, repeat4: before98118 FAIL136out/135mismatches;
after87371 PASS128out/0mismatches+End.

Store token dataout now reads the registered early CReg port. Read-continuation
refs retain their existing path. A separate rule snapshots store-token visibility
into a DWire; acknowledgement uses that snapshot to clear the slot actually
selected. Direct early-port read/late-port write inside acknowledgement was
rejected by compilerG0004 (82852). This failed attempt is retained.

Only the focused ordinary-input timing case is proved so far. Backpressure,
retile token contention, and fabric throughput need revalidation. Root unchanged.
