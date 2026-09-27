# Passthrough PMU reference feedback is optional

## Failure mechanism

DFlash's frozen config46 at PMC(4,1), SID0 enables `passthrough` yet routes token output1 back to input0. This is a data-only FIFO in the RMU: ref-output and token-input completion are pre-acknowledged, and BSV_PMU does not emit reference tokens or their End. Hybrid output handshakes nevertheless eagerly open every configured target. The phantom feedback connection acquires a transport lifetime that cannot close, so group completion waits forever even after every suboperator is done.

This explains the observed all-done/busy scheduler state without a stop-token mismatch. Actual generated-model diagnostics and exact replay remain separate confirmation gates.

## Scoped repair

`internal_pmu_token_channels` treats passthrough's unobserved direct token self-loop as logical bookkeeping. Packing, lane assignment, and routing omit it together, and token indices become disconnected. No ABI field or RMU behavior change is required: the existing passthrough bit already means no reference stream. Externally observed or non-closed passthrough reference connections fail explicitly. Genuine reference streams keep external feedback when repeat=0, and preserve internal replay or folded RepeatStatic when applicable.

No global switch to payload-triggered handshake opening is made. Storage, ranks, and payload operations are preserved.

## Tests

Seven release packing/codegen tests pass, including a new regression that failed before the fix. Genuine external and internal reference modes remain covered. Existing fold-static-token-loop, BinaryMap stop checking, and row/column framing tests pass.

The isolated BSV test uses production HandshakeOutput and HybridVCSourceEndpoint, with setup, endpoint-readiness, and credit replies fully supplied:

1. Eager opening + configured phantom target: transport opens without payload and remains non-idle.
2. Payload-triggered baseline + same unused target: no transport opens.
3. Eager opening + omitted phantom target: no transport opens, preserving eager behavior for real targets.

Run the three-mode fixture with `python3.11 investigations/new-models/tools/check_phantom_passthrough.py`.

## Exact-placement A/B

`omit_passthrough_self_targets.py` reads an existing PackedConfigs file, writes a copy, and changes only a passthrough's target that exactly matches its physical location, SID/type, and token input port. External reference targets are rejected. It records hashes and every changed configuration. The original DFlash copy produced seven removals, including config46; no PnR or substrate rebuild is needed for this diagnostic instruction-only variant. The parent owns encoding and full hardware replay.
