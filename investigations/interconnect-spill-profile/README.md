# On-chip DLSM neighbor-read profile

Local native Bluesim investigation and fix for [issue 130](https://github.com/const-antin/elasticy-integrated/issues/130), based on main `771e9b572de6979e9fc9254ebcc9502cbdbb87db`. The fix changes the PMU neighbor-read pipeline. PR 112 is untouched.

## General retirement continuation follow-up

The local `fix/pmu-retired-page-continuation` branch follows main `fef018594357a78545241f380b8f7c881ec3800e`. It removes one request-staging cycle after retirement, without bypassing retirement or filtering modes. Uncontended remote page transitions take **nine/twelve cycles instead of ten/thirteen**. Each of the eight 2,560-tile mesh passes takes **4,291 cycles instead of 4,483**, a **4.3% cycle reduction**. The passthrough fixture's 775-tile neighbor segment takes **1,543 cycles instead of 1,639**. Within-page service remains one response per cycle without contention.

The common retirement rule establishes the continuation and publishes it on a wire. A separate rule can enqueue that request in the same cycle when the full load buffer is empty and existing read-ownership/configuration checks permit it. Both this rule and normal issuance use `remoteLoadRequest`, preserving parallel frame limits and release-on-End successor suppression. A Boolean records that retirement's pending cursor has already been issued; a cleanup rule clears that cursor on the next cycle, independently of buffer space and SRAM ownership. Normal issuance cannot duplicate it. If the shortcut cannot issue, the original pending request path proceeds normally. No future consumer draining is assumed, no additional burst is prefetched, and buffer capacity is unchanged.

Keeping the outgoing request FIFO write in a separate rule is essential: a direct write inside retirement made BSC serialize retirement and local read issuance, halving local-control throughput. That rejected experiment is retained as a negative control. `run.py --expect-pipelined` now checks both one-cycle remote service and one-cycle local-control throughput.

The repeated fixture includes `+stall_boundary`: it stops output for 128 cycles immediately after each complete remote page. Both boundary-stop cases, including combined blocked response transport, exercise **1,528 stops** and check all 20,480 payloads, stop metadata, one End, a quiet tail, and zero off-chip traffic. Qualification uses three simple profiles, nine repeated profiles, and `regress.py --continuation` for the original 42 cases plus eleven remote accumulation and parallel traversal cases. Spilling Shuffle chains are checked with `retirement/run-shuffle.py`; it uses the existing golden-model fixture generator and a two-PMU native test. All **69/69 local native cases passed**, including four spilling Shuffle cases. Local control throughput matches main, and none of the 42 baseline regression cases took more cycles. Current receipts are under `retirement/`. No full application or DAM fabric throughput sweep was repeated for this follow-up.

The earlier restricted acknowledgment shortcut (`a208f9e4`) saved two cycles for ordinary stored-buffer reads by sending before retirement. It has been superseded by the common retirement implementation. `page-ack/` retains that earlier experiment's evidence and source identities; its timing and qualification apply to that historical code, not the current implementation.

## Pipeline fix

Uncontended neighbor reads now produce **one response every cycle within a page**. The response rule clears CReg port 0 after transferring its response into the reply queue; the request rule observes port 1 and may admit the replacement that same cycle. Ordinary registers retain the prior response's metadata until the end of that cycle, when replacement metadata is written. Other SRAM users and configuration retain the conservative port-0 ownership check. Only neighbor replacement admission uses port 1.

A two-entry bypass reply queue has separate registered occupancy accounting. Admission requires an empty queue, reserving room for an older response and one replacement even if outgoing delivery blocks. The old response clears pending only when its enqueue succeeds. This avoids the FIFO guard scheduling cycle that would otherwise order admission before response enqueue, opposite to the required retirement order. Bypass delivery keeps uncontended transport latency unchanged.

The fixed profiles pass ten native cases: three simple controls and seven repeated-buffer cases. Both bus and mesh explicitly require **all** uncontended within-page spacings to equal one, for each host. Earlier baseline logs fail this same contract with spacing two; `pipeline-negative-control.json` records that comparison.

| Measurement | Baseline | Fixed |
|---|---:|---:|
| One-hop simple neighbor segment, 775 tiles | 2,317 cycles | 1,639 cycles |
| Full repeated-buffer mesh pass, 2,560 tiles | 5,827 cycles | 4,483 cycles |
| Neighbor segment per mesh pass, 1,536 tiles | 4,794 cycles | 3,450 cycles |
| Local control throughput | 1 tile/cycle | 1 tile/cycle |

The repeated-buffer case has **23.1% fewer cycles per pass**, and the neighbor segment's throughput improves **39.0%**. Both hosts' architectural within-page bubbles disappear. Page gaps remain ten/thirteen cycles: page-continuation overlap is a separate change.

The seven repeated cases check all payloads, stop tokens, exactly one data End, quiet-tail behavior and zero off-chip traffic across all endpoints. They include a shared-route background flow (19,423 packets, all checked and drained), 128-cycle response-delivery holds, periodic 128-cycle output holds, and both holds together. The held cases exhibit output gaps of at least 128 cycles, establishing that backpressure was exercised. With route contention, spacing can still exceed one due to actual link backpressure; the regression's one-cycle requirement applies to uncontended cases.

The 768-tile local repeat control still emits 6,144 tiles in 6,144 consecutive cycles. The existing local passthrough check also retains the baseline's exact timing: first tile 1,155, last tile 1,410, 256 tiles in 256 cycles, zero gaps.

Fixed evidence is in `pipeline-basic-results.json`, `pipeline-repeat-results.json` and compressed `logs/pipeline-*.log.gz`. The focused correctness runner is `regress.py`. All **42** focused native cases pass, covering local passthrough and its stalls; remote partial/full/pending/evicted End; neighbor-to-off-chip replay; eight mixed reader/atomic cases; four reciprocal-accumulation cases; owner forwarding/contention; sixteen parallel End variants; capacity recovery; and hosted reads under a blocked local consumer. Together with the ten profiles, **52/52 native cases pass**. `pipeline-regression-results.json` records these cases, native library digests, and source identities; `pipeline-validation.json` summarizes the qualification. The baseline measurements below describe the original main hardware. No full application run or sweep was repeated for this focused change.

The reported symptoms are real architectural limits: serving PMUs alternate SRAM request and response, and each page continuation waits for the previous page's final response to be consumed. A routed mesh increases the exposed continuation latency with distance. The serialization itself predates the mesh change; this investigation does not establish the application's exact historical regression magnitude.

## Native measurements

Seven cases passed, including every payload, expected stop tokens, exactly one data End, a 100-cycle quiet tail, and zero off-chip stores, reads or eviction writes at **every** endpoint. The runner checks explicit success markers and failure text, actual transport selection, hardware digests before/after, and executable/shared-library digests. Exit zero alone is insufficient.

The simple two-PMU fixture holds output while storing 1,800 tiles. Its 1,025-tile local prefix drains at one tile/cycle. Its 775 neighbor tiles have two-cycle spacing within pages and ten-cycle gaps across pages: 775 tiles in 2,317 cycles, **0.33448 tiles/cycle**. The old shared-bus transport and the current one-hop mesh have identical timing. A separate 768-tile local control drains in 768 cycles.

The three-PMU fixture matches issue 130's source configuration: rank 2, 2,560-tile size hint, storage limit 5, repeat count 8, repeat rank 2 with promotion, eviction priority 4, no parallelism/accumulation/passthrough. Three 1,024-tile SRAMs accommodate the working set without off-chip storage. The reader is at `(2,0)` and hosts are at `(1,0)` and `(0,0)`. All **20,480** payloads are checked, including rank-2 stops at the end of earlier repetitions and a promoted rank-3 final stop.

Every one of the eight passes has the same timing:

| Transport | Full 2,560-tile pass | Full-pass tiles/cycle | Neighbor segment, 1,536 tiles | Neighbor tiles/cycle |
|---|---:|---:|---:|---:|
| Shared bus | 5,762 cycles | 0.44429 | 4,729 cycles | 0.32480 |
| Current mesh | 5,827 cycles | 0.43933 | 4,794 cycles | 0.32040 |
| Mesh with background traffic | 5,827 cycles | 0.43933 | 4,794 cycles | 0.32040 |

The local repeat control checks 768 × 8 = 6,144 tiles, in 6,144 consecutive output cycles. Its hint is reduced to 768 to match that control's extent; the other source settings match the repeated-buffer case.

At both neighbor hosts, every within-page response spacing is **two cycles**. Adjacent-page gaps are ten cycles with either transport. The further host has twelve-cycle gaps with the bus and thirteen-cycle gaps with the mesh. Its measured response transport latency increases from one to two cycles. Mesh adds **65 cycles per complete pass**, a **1.13% cycle increase**; the neighbor segment increases **1.37%**. The old bus still routes control requests through the intermediate PMU, so the comparison changes the payload transport while keeping the current PMU/control protocol.

The background stream offers a packet on every other cycle from `(0,0)` to `(2,0)` during replay, sharing the reply route and destination. Real far-host responses take priority over that stream's injection. All **21,243** admitted background packets arrive once, in order, and drain before success. This particular offered traffic adds no replay delay. It does not qualify saturated contention or the application's actual traffic pattern.

Aggregate remote-output rates across all repetitions include the local prefix between remote segments, so they are lower than each individual neighbor segment. For example, aggregate mesh remote output is 12,288 / 45,611 = 0.26941; interpreting that as pure remote service throughput would mix in seven local replay intervals. The analyzer records both aggregate and per-pass rates.

## Causes and history

`elasticy/src/SMU/BSV_PMU.bsv` contains:

- One-cycle SRAM latency (`bram_cfg.latency = 1`, around line 485).
- A single saved neighbor request context and `rg_nbr_bram_pending` (around lines 569–650).
- `phase4_handle_req_data` requires `!rg_nbr_bram_pending`, issues a port-B read and sets it (around lines 4371–4413).
- `phase4_handle_req_data_rsp` consumes that read's response and clears it (around lines 4435–4459). The generated schedule tests the ordinary register, so response clearance cannot enable another request in that same cycle.
- A one-entry `neighbor_replies` reservation and only one outstanding neighbor burst (around lines 793–800).
- `do_ack` arms the next page after consuming the current page's terminal response (around lines 5416–5448). The producer streams one page, not its successor page.

The pending guard is present in `efcbf33c` (September 24) and in the parent of the bus-to-mesh change `c67361b9` (September 28). The mesh commit has no diff in `BSV_PMU.bsv`. Its current routing implementation permits every router output to forward each cycle; measured one-hop transport is not responsible for the alternating SRAM cadence.

The single context and reply reservation explain the conservative serialization: simply removing the pending guard would allow newer requests to overwrite metadata or consume unreserved reply capacity, and port B also serves local reads and accumulation. This is a correctness mechanism in the current implementation, not an intrinsic SRAM bandwidth limit. Author intent beyond that is unknown.

The reported 9–13-cycle gaps imply about `8 / (14 + gap)` = 0.296–0.348 tiles/cycle even without other stalls. A 0.279 application window can additionally reflect longer transitions, output backpressure, arbitration, changes of storage owner, or how the measured window includes other work. Issue 130 provides the configuration but no trace/run location, so the remaining difference cannot yet be attributed precisely.

## Recommended implementation work

The serving pipeline is complete. It retains one owned SRAM request context and replaces it only after the prior response transfers into reserved reply storage. Allowing multiple outstanding SRAM reads would additionally require queued request metadata; that is unnecessary for the current one-cycle SRAM latency.

Then overlap page continuation. A successor pointer must become available before the last tile is consumed—either through early page metadata or a bounded continuation mechanism at the host—and the requester must reserve space for both bursts. Preserve ordering, repeat retention, terminal stops/End, migration and deallocation; prefetch must not retire a still-live page. Fetching only when the terminal response arrives hides the consumer-ack portion, but still exposes pointer/transport latency.

The serving change is qualified with uncontended timing, held-output, held-transport and shared-port/accumulation cases. A future continuation change should reuse that matrix and be checked against the application trace. Page continuation remains future work.

## Reproduction and evidence

From the repository root, with BSC 2025.07 on PATH:

```sh
python3 investigations/interconnect-spill-profile/run.py --expect-pipelined --out /tmp/spill-basic
python3 investigations/interconnect-spill-profile/run.py --repeat --expect-pipelined --out /tmp/spill-repeat
```

`--build-dir PATH` permits BSC dependency-checked reuse of a shared build directory. Final measurements used `/tmp/elasticy-memory-validation/pmu-throughput/bsv`, with selected PMU hardware, four-bit simulated scalar storage and `-O0` native linking. Timing is simulated hardware cycles, not host wall time or numerical model accuracy. Request control links are native PMU FIFO connections; payload replies use the production `mkNeighborMesh` or the legacy bus fixture. Both transports share the same destination staging queues. DAM boundary lanes, a full application, and a capacity sweep are outside this isolated measurement.

Fixtures: `elasticy/test/PMUNeighborSpillProfileTest.bsv` and `PMUNeighborRepeatProfileTest.bsv`. `basic-results.json` and `repeat-results.json` retain hardware identities and all timing histograms. Full native logs are compressed under `logs/`; `log-manifest.json` records raw and compressed digests. Build logs are retained. Temporary binaries and original logs are under `/tmp/elasticy-spill-profile/final-basic` and `final-repeat`.

The focused regression matrix can reuse the same dependency-checked build directory:

```sh
python3 investigations/interconnect-spill-profile/regress.py --out /tmp/spill-correctness --build-dir /tmp/spill-repeat/bsv
```
