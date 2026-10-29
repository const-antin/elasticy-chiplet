Batch/attention-merge overlap experiment (2026-10-29)

Requested scope: 8x8 only initially; BS=2,4,8,16; ISL=131072; C=8;
local memory 1 tile/cycle/chiplet and directed-side interchip BW=1;
hop latency1; regular PMU; neighbor-only links; 20 connections/link.
Try grid_n=4 first. Diagnose and improve packing before increasing grid_n.
Any larger-grid fallback is a separately labeled experiment.

Remote isolated source:
/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029
Copied from measured chiplet-live-topk-20261014, not the subsequently changed
local worktree. Prior results and ongoing local changes are preserved.

The prototype is NOT yet a validated timing result. Graph construction passed
for reduced BS2 baseline and BS16 overlap. Numerical and hardware validation
are still required. No new hardware run has completed.

Semantics:
- Every request has independent input, KV cache, current token, and live TopK.
- QKV and output projections use B-row matrices, sharing projection weights.
- Attention schedules [head partition, request, local KV head, GQA query].
  Requests add temporal KV-head slots, not extra physical attention engines.
  Each request's KV cache is read once; grouped GQA reuses each bounded block.
- Expert dispatch uses separate live TopK and request-major expert waves.
  No cross-request expert weight sharing is claimed in this first schedule.
- Overlap remaps global merge operations into the local scan phase, retaining
  all partial-drain PMUs. Normalization remains downstream. Numerical state
  merge formula is unchanged; packing must prove concurrent residency.
- Synthetic full BSV payloads require one timed mask override per request.
  Real-data numerical validation is a separate gate.

Reproduce source overlays:
  python3 make_batched.py
  python3 make_program.py
Copy gpt_oss_batched.py to step_tl/end_to_end/ and gpt_oss_layer.py to
example/programs/ in an isolated copy of the recorded baseline source.
GPT_OSS_BATCH_SIZE selects B; GPT_OSS_OVERLAP_MERGE=0/1 selects the schedule.
Do not apply the old single-request audit unchanged: it assumes one TopK,
one output row, and fixed KV counts. Extend audits before accepting timings.

Numerical simulator toolchain:
Rust1.92.0 hit an internal compiler error while building Symbolica0.16.
Retry uses installed Rust1.88.0; build logs retained on Lagos under validation/.

Streaming revision (supersedes the prototype described above):
The user requires a streamed request dimension and fixed hardware pipelines.
The initial unrolled FFN prototype passed all eight reduced numerical tests,
but its compile queue was stopped before placement/timing and is not the
requested implementation. Its source remains only as development provenance.

Current overlays: gpt_oss_streamed.py, gpt_oss_experts_streamed.py, and
 gpt_oss_streamed_program.py (installed remotely as gpt_oss_layer.py).
Regenerate with make_streamed.py then make_streamed_program.py after the two
base generators. check_streamed.py validates the new path, and
qualify_streamed.py owns validation/streamed-campaign.json on Lagos.

One live TopK processes all request rows. It emits [request, expert-slot]
indices to a fixed set of dynamic weight readers and TP pipelines. Constants
repeat with a zero request stride. One sidecar contains B mask lines consumed
sequentially by the existing timed TopK override. Expert phases remain fixed.
Attention continues scheduling request/KV-head slots through fixed engines.
Projection and attention-output row adapters may grow with B; their growth
must be distinguished from duplicated compute engines. shape_streamed.py
records full-model operator counts and checks fixed Scan, RandomOffChipLoad,
TopK, KV reader, and phase counts.

A real streamed-batch fork/join stall was found and corrected: the routing
max/sum bypass buffers had collected every request before releasing any
probabilities. With depth2 test channels, expert readers backpressured the
last index while routing waited for that index. Routing bypass buffers now
hold one request at a time using an explicit singleton inner axis. The first
BS2 complete-layer numerical check passes with this correction.
No new hardware timing result is claimed yet.

Compact streamed revision (current candidate):
Use gpt_oss_compact.py, gpt_oss_experts_streamed.py,
attention_request_streams.py, and gpt_oss_compact_program.py. The latter is
installed as example/programs/gpt_oss_layer.py in the isolated source.
make_compact.py derives the library and graph from the recorded baseline.
The full-model shape audit passes with exactly 8432 STeP nodes at BS1/2/4/8/16:
one TopK, 192 Scan operators (three per chiplet), 322 random readers (321
expert readers plus the router lookup), and 128 external KV readers. Request
rows interleave through fixed head distribution paths; no per-request
projection/attention/FFN pipelines or phases are generated.
All eight small real-data complete-layer tests passed for the compact graph.

Overlap also enables per-head local and intermediate partial-state drains.
Merely co-locating phases would leave whole-batch Bufferize operations in the
way. The final root retains a complete drain buffer before the separate
normalization phase, preventing that phase boundary from blocking the scan.
This final early-partial variant passed the BS16 numerical test; the sweep
runner repeats numerical checks for every batch before any timing run.

Current Lagos launchers:
 scripts/qualify_compact.py (PID2962163): all eight numerical gates, then
 BS2 baseline/overlap compile and placement pilots at grid_n4.
 scripts/run_compact_sweep.py (PID2964586): waits for those pilots, runs final
 per-head-drain tests, encodes and runs all eight variants, at most two
 64-chiplet simulations concurrently. Serial placement; stop on failures.
The recorded continuation watches that specific pilot PID; update it when
replaying with a new launcher. It never silently increases grid_n.
Progress files:
 validation/compact-campaign.json
 example/out/compact_batch_sweep/queue.json

Full BSV audits:
audit_live_topk_batch.py is installed as scripts/audit_live_topk.py remotely.
It requires B timed selections and B*k*per-expert-tiles reads at every dynamic
reader, and verifies each request's reads follow that request's TopK result.
The existing bounded-attention address audit derives head coverage from the
expanded request/KV-head ownership ranges. Full completion still checks every
writer's encoded shape and End, instruction hashes, quiet completion, PMU
backend, route ownership, and neighboring chiplet links.
The neighbor runner's sidecar preflight now validates B mask lines, each with
four selected experts, instead of parsing a single line.

Eight-point hardware continuation is now queued (not yet measured). Its first
stage is waiting for the grid_n4 placement pilots. Native hardware is reused
from the verified BW1/latency1 baseline selection; no hardware architecture
change is introduced by batching. The final merge-overlap shape audit also
checks batch-independent node count. Read timelines use extract_batch_timeline.py:
KV counts come from accepted-address audits rather than the BS1 constant, and
overlapping local+merge context IDs are not mislabeled as merge-only.
