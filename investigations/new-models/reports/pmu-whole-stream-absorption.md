# PMU whole-stream absorption review

## Proven source of stream size

An ordinary AddressReader's executable `out_shape_tiled` with all-positive static extents and no ragged axes is suitable; a pure Broadcast preserves each branch's stream. NodeMeta.out_shape is not an upper bound. Neither taking the maximum of two stale estimates nor dividing an unverified output estimate by repeat count proves input volume. The DFlash example's real input is320 tiles, not its stale40 metadata; repeat4 expands output to1280 without reducing the input storage demand.

For a regular physical shape and rank r: chunks=product(outer axes before the last r), chunkTiles=product(last r). The reader's codegen prepends a leading singleton for framing in some cases; that does not change either product. Use checked products and reject unknown transforms. A shape length alone is not a stop-depth certificate.

## Hardware gates

`ReconfigurableMemoryUnit.bsv` admits a new ordinary chunk only when live_count+1 <= storage_limit. Once admitted, capacity_filling lets that chunk finish at the exact limit. End bypasses this gate and reserves no new chunk. Therefore an ordinary single full-stream chunk can be sufficient even without the rank15 release-on-End form, provided physical storage and reference routing are valid.

The ordinary rule does not generalize to retile/parallel/accumulation modes. Parallel admission uses a tile capacity_unit and clips unit_count to min(storage_limit, atomic+1). Accumulation has distinct close ranks and retirement; external accumulation bypasses the normal counter. Passthrough and Shuffle also require different proofs.

Physical allocation is per chunk/set: a plain chunk boundary starts a new VP. A conservative local storage requirement is chunks * ceil(chunkTiles / FRAMES_PER_SET) sets, not merely total tiles. For example3*341=1023 tiles still needs129 eight-frame sets, exceeding128. Available storage must also account for other retained allocations; a nominal capacity is not a reservation.

## Reference pacing

Memory capacity alone does not prove absorption. Core storeCanCommit blocks a closing tile while rg_pending_token_out is occupied. A closed internal reference loop has finite buffering and ultimately stalls behind a blocked data consumer. Count1/nonpromoting feedback removes routing overhead but does not create unlimited reference capacity.

For the current ordinary nonparallel synthesized core, eight reference positions appear available without retiring output: core pending1, token egress2, RMU held1, token ingress2, active read1, lookahead1. The lookahead rule explicitly accepts during internal repetition. This is a bounded hardware-specific argument; it must not be extrapolated to unlimited chunks or other modes. Additional data ingress may accept a final uncommitted closing tile and End beyond those reference positions.

## Blocked-output fixture

`PMUWholeStreamAbsorptionTest.bsv` withholds every downstream read until all input tiles AND End have been accepted from the upstream FIFO. If admission stalls for10000cycles, it releases reads for recovery and reports that outcome separately. No reconfiguration happens during this test. The producer-facing acceptance includes the synthesized ingress pipeline; it does not assert that every beat already reached BRAM.

Current scalar1, tile16x16 cached production hardware, size_hint40 (general path), storage_limit=chunk count, no accumulation/retile, internal count1 or4:

| Chunks | Copies | Input tiles | Full input+End acceptance cycle | Output tiles | Result |
|---|---|---|---|---|---|
| 8 | 1 | 320 | 964 | 320 | PASS |
| 8 | 4 | 320 | 964 | 1280 | PASS |
| 9 | 1 | 360 | 1004 | 360 | PASS |
| 9 | 4 | 360 | 1004 | 1440 | PASS |

All outputs, data End, absence of exposed reference traffic and RMU completion were checked after release. Thus eight chunks demonstrably absorb this stream with no consumer progress, but eight is not a measured sharp maximum. Nine also fits, plausibly because the tail and End can remain in the data ingress pipeline. No larger capacity or arbitrary graph case is claimed.

Evidence: `artifacts/hardware-debug/pmu-whole-stream-absorption/` contains cache-bound manifest, exact fixture, commands and logs. Reproduce with `check_pmu_identity_feedback.py --cache /tmp/pmu-whole-node-profile/combined --output <fresh-directory> --absorption`.

## Recommended bounded classifier

The profile agent's single-chunk proof through static reader/Broadcast is a safe conservative first extension; unknown/multichunk streams still need an inserted boundary. A further <=8-chunk extension should combine an executable framing certificate, the explicit reference credit bound, and per-chunk set allocation accounting. The successful eight-chunk fixture supports that particular ordinary path; it does not license max(metadata estimates) as a capacity proof.
