# Bounded DFlash sharding review

Reviewed the opt-in `q_head_groups`, `kv_head_groups` and `attention_weight_groups` changes in `investigations/dflash-layer/config.py` / `rolled.py`, plus their three focused numerical tests. This was a source/evidence review; it launched no simulator or compiler jobs.

## Finding fixed: default graph identity changed

The initial attention-weight change constructed the default `ow` reader after splitting Q/K/V streams. Although the mathematics was unchanged, construction order changed graph IDs and the default protobuf digest (`6431…` rather than the published `56419…`). This is material to exact graph provenance and placement reproduction.

The implementation now creates the default reader before splitting and preserves the original `map(split_heads, (q, kr, vr, ow))` order (`rolled.py:226–248`). Independently inspected `/tmp/dflash-default-after-ow2-order/results.json` and its `layer.pb`: native validation passed at185658cycles, and both the recorded and computed SHA256 are exactly:

`56419ae66f00d4e52a35c2aa3d7635b2104886252549eadb7a4a484d081af7e2`.

## Checks and boundaries

- Q and output-weight readers use strided head indices, consistent with round-robin lane dispatch/reassembly. The Q test checks all32 heads; the combined KV test checks all8 K/V heads and all32 Q heads, avoiding the head-zero-only blind spot in the general validator (`test_dflash_q_head_groups.py:31–45`, `test_dflash_kv_head_groups.py:33–61`).
- Source parallelism is explicit: Q4 creates four readers; KV4 currently has one shared reader per K or V projection and parallel MMU lanes, not four KV weight readers. The attention-weight test checks two independent sources; the completed strict trace reports20480tiles from each, with other source totals unchanged.
- Replacement attention-weight readers clip the implicit outer closure to match flattened operands (`rolled.py:254–258`). This is a specific operand adjustment; it does not add automatic PromoteOuter nodes. Existing strict-lowered evidence for the tested two-reader graph passes at105188cycles, with graph SHA `2a9651a08f110262d7860d41929250bf133b2c06983825ba3bdd372d0c8fcc8c`.
- Configuration validates positive integers before modulo checks, head divisibility, allowed attention reader counts, and rolled schedules for sharded modes (`config.py:37–64`). The CLI exposes dataclass fields, including the new options.

No additional concrete correctness blocker was identified in this bounded review. This does not cover every head count, context length, schedule or group combination. The corrected default digest is verified; the implementation owner is separately checking regeneration of the opt-in two-reader digest before publication.

Native tests check float32 numerics against reference calculations with synthetic inputs/weights. Strict DFSIM checks lowered stream framing and completion. Hardware runs with mocked tensors validate token/control liveness and timing, not checkpoint BF16 numerical arithmetic. Those evidence classes must remain distinct in performance claims.
