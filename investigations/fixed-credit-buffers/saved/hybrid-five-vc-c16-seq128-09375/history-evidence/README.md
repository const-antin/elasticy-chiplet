# Fixed-credit selector buffering experiment

**Current design constraint (user decision, 2026-09-20): retain one-entry
`mkPipelineFIFOF` internal stages.** Bypass/depth-two variants below and in the
upstream investigation are diagnostic experiments, not proposed production
changes. The actual critical MUL → ADD → Broadcast group sustains II=1 with
pipeline FIFOs: 256 tiles on each output in 256 consecutive cycles. See
`compute-ii1-results.json` and `ComputeGroupII1.bsv`.

The historical results below use a frozen model with local hardware overlays;
they must not be interpreted as current-main performance. See
`UPSTREAM_RESULTS.md`, `BASELINE_VERSION_WARNING.md`, and `FIFO_PROVENANCE.md`.

Program-only experiment against the frozen `ptfix-relay` baseline. Hardware and
network credits (14) are held fixed. Tensor arithmetic is mocked by the existing
simulation harness; completion, metadata, counts, stream order and End are checked.

## Choice and hypothesis

`g25` broadcasts a selector toward both the KV reader/Partition in `g27` and
the Reassemble selector input in `g101` (ch321, input 2). `g24` similarly
broadcasts toward `g28` and `g69` (ch323, input 2). Both destination groups
have an unused PMU stage *before* their metadata operators. Baseline mean
outstanding tokens are 14 on both selector channels, with offered work blocked
without credit for 70.6% and 70.04% of the sampled cycles respectively.

Hypothesis: a self-draining PMU FIFO on the selector input accepts early
selectors and returns network credits, allowing the common upstream broadcast
to advance the reader/Partition branch independently of Reassemble consumption.
This can improve end-to-end execution without adding network hops. Destination
queue time by itself does not prove this mechanism; local relief must produce
producer progress and reduced execution time to count as success.

Each candidate fills exactly one previously unused PMU configuration with
`passthrough: True`, data input/output 2 and token indices 3. Input 3 is unused;
the existing Broadcast produces output 3 only at a later stage. Passthrough
suppresses the PMU token stream. Rank 1, no transforms, repeat count 0, and the
existing passthrough storage settings match the proven g25 buffer. Storage is
provided by the existing PMU allocation/spill mechanism; this is not a new
hardware allocation or a claimed minimum-size buffer.

No location, target, channel identity, phase order, or other operator changes.
The configurations live in separate ignored research-output directories.

## Reproduce

From the repository root, on a machine with the saved research artifacts:

```sh
python3.11 investigations/fixed-credit-buffers/prepare.py 101
python3.11 investigations/fixed-credit-buffers/prepare.py 69
python3.11 investigations/fixed-credit-buffers/prepare.py 69 101
python3.11 example/out/issue52-study/grid-n2/run.py \
  --candidate selector-buffer-101 --run-name selector-buffer-101 \
  --model example/out/issue52-study/model14-n2-ptfix/node
```

The preparation refuses to overwrite existing candidates. Use the corresponding
candidate for g69. The simulator requires local Unix socket access. Initial
sandbox runs failed before workload execution; actual simulations use distinct
`selector-buffer-101-ipc`, `selector-buffer-69-ipc`, and
`selector-buffer-control-ipc` run names and the already encoded instructions.

```sh
python3.11 investigations/fixed-credit-buffers/analyze.py \
  selector-buffer-control-ipc selector-buffer-101-ipc selector-buffer-69-ipc \
  selector-buffer-69-101-ipc
python3.11 investigations/fixed-credit-buffers/compare_streams.py \
  example/out/issue52-study/reverted_s1_c8/selector-buffer-control-ipc \
  example/out/issue52-study/reverted_s1_c8/selector-buffer-101-ipc \
  example/out/issue52-study/reverted_s1_c8/selector-buffer-69-ipc \
  example/out/issue52-study/reverted_s1_c8/selector-buffer-69-101-ipc \
  --normalize-reference-addresses \
  --output investigations/fixed-credit-buffers/metadata-comparison.json
```

The checker compares ordered data/End payloads per physical route, source port,
and destination stream identity, ignoring cycle timestamps and control-handshake
traffic. It detects differences on the historical ch727-relay run as a negative
control.

## Results (2026-09-20)

| Program | Execution cycles | Change vs control | Reader span rates (104 / 120) |
| --- | ---: | ---: | --- |
| Unchanged control | 26,998 | — | 0.6840 / 0.6741 |
| g101 selector buffer only | 27,438 | +1.63% | 0.6641 / 0.6555 |
| g69 selector buffer only | 27,068 | +0.26% | 0.6819 / 0.6720 |
| **Both selector buffers** | **25,946** | **−3.90%** | **0.7182 / 0.7073** |

The control reproduces the historical 26,998-cycle result exactly. Both buffers
together save 1,052 cycles (4.05% speedup). The two single-buffer controls show
that the improvement is not attributable to either insertion alone. Each arm
was simulated once; this is a deterministic frozen-model experiment, not a
multi-workload or hardware timing study.

In the 10k–15k cycle ledger, both buffers eliminate offered-but-no-credit stalls
on their selector channels. ch321 destination wait falls from 39.073 to 0.082
cycles, outstanding tokens from 14.00 to 3.49. ch323 destination wait falls from
36.720 to zero, outstanding tokens from 14.00 to 3.84. Thus the intended local
mechanism works and, jointly, improves whole-program execution. Remaining
data channels ch328/ch331/ch485 still average approximately 14 outstanding
tokens, so this does not remove all pipeline backpressure.

Do not report the g101-only busy-window improvement as an end-to-end win:
reader 104's 10k–15k rate rises from 0.5850 to 0.7286 while total execution
regresses. The paired candidate's full reader spans improve by about 5%.

All arms drain and pass the existing validator: each reader has exactly 15,104
issues/responses/outputs and one End. All 238 stream identities (607,651
baseline data/End messages) match in order and payload after normalizing PMU
reference addresses. Raw hashes differ on two self-reference streams at
(3,10) and (4,9), each with 257 messages. After replacing only the address in
`Tag_Ref` values, these streams also match, including deallocation flags and
stop/End metadata. This is consistent with timing-dependent allocation changes;
it does **not** prove reference referent identity or numerical attention
equivalence. The raw mismatch report is retained in `stream-comparison.json`;
`metadata-comparison.json` records both raw and normalized comparisons for all
four arms.

The model SHA-256 is
`c10e85905fdbefd21038af5bf4460b0f4122e5437da9de6c2a6c4d9ae61abf68`.
The baseline instruction hash still matches the historical result. No RTL,
fabric dimensions, credit count, routing, placement, or existing program files
were changed. The winner remains a separate candidate at
`example/out/issue52-study/grid-n2/selector-buffer-69-101/`; its two-line config
patch is also retained here as `winning-config.patch`. This does not integrate
automatic selector-buffer insertion into the compiler or validate current-main
hardware; it establishes a program-only improvement on the frozen reference.
