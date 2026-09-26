# Issue67 versus the minimum-traffic run

[Issue67](https://github.com/const-antin/elasticy-integrated/issues/67) is **not the observed throughput limiter in this run's activation replay path**. The issue's singleton-chunk mechanism differs from the selected eight-tile chunk, and the logs show no repeated handoff bubbles. This does not mean the issue is fixed generally, nor that the GEMM successfully completed.

The issue was read directly with gh issue view67 on2026-09-21. Its always-ready, no-interconnect probe uses rank1 **one-tile chunks**, storage_limit5, repeat16, promotes=True. It reports2048 outputs over2429 inclusive cycles (84.3145%), with three empty cycles at every16-output chunk handoff. It explicitly excludes startup/End drain and does not establish the old rank2 measurement. Current GEMM uses rank1 **eight-tile chunks**, repeat16, promotes=True, and the fixed seven-set small pool. A chunk generates128 replay outputs, so even transferring the same hypothetical three-cycle penalty would yield128/131=97.71%, rather than16/19=84.21%. That hypothetical recurring penalty is absent in the observed trace.

## Evidence from existing logs

Source run: `example/out/mmu-three-buffer/min-traffic/m1024_k128_n256/hwsim/dam/run-9kadpgd4`. Parse each node's `RMU[x,y] DATA_OUT: enqueued tile to output_fifos[0]` events. Each node contains oneMMU; emitted PackedConfigs has no active external Bufferize PMUs, and MMU A uniquely uses output port0 (W and output C use port1). Therefore these events isolate the A replay buffer. Native print time divided by10 gives cycles, consistent with corresponding interconnect CC/failure time. No RMU data-End markers occurred before the failure, so these DATA_OUT entries are payloads, not an included End print.

Every node has exactly two non-unit inter-enqueue intervals:

1. After its first two prefetched outputs, one startup/supply wait of249–1374 empty cycles.
2. After output8194, one three-empty-cycle pause, near the8192-output boundary between the two logical K blocks, with the two-entry prefetch lead.

All remaining output intervals are one cycle, including every128-output chunk boundary. The second pause is consistent with a logical K/weight transition; the log alone does not establish its exact cause. It is not a three-cycle pause recurring once per128-output replay chunk.

| Node | A outputs observed | Initial wait cycles | Inclusive first-to-last rate | Rate after initial two-output prefetch wait |
| --- | --- | --- | --- | --- |
| 0 | 15547 | 1092 | 93.420% | 99.9807% |
| 1 | 15264 | 1374 | 91.725% | 99.9803% |
| 2 | 15616 | 1021 | 93.846% | 99.9808% |
| 3 | 16166 | 472 | 97.146% | 99.9814% |
| 4 | 16352 | 286 | 98.263% | 99.9817% |
| 5 | 15822 | 815 | 95.084% | 99.9810% |
| 6 | 16114 | 522 | 96.845% | 99.9814% |
| 7 | 15875 | 762 | 95.403% | 99.9811% |
| 8 | 16267 | 370 | 97.758% | 99.9816% |
| 9 | 16027 | 575 | 96.519% | 99.9813% |
| 10 | 16384 | 249 | 98.485% | 99.9817% |
| 11 | 15913 | 723 | 95.637% | 99.9811% |
| 12 | 15897 | 704 | 95.742% | 99.9811% |
| 13 | 16140 | 497 | 96.995% | 99.9814% |
| 14 | 15684 | 952 | 94.260% | 99.9809% |
| 15 | 15708 | 929 | 94.399% | 99.9809% |

The final column uses `(count-2)/(last_cycle-third_output_cycle+1)` and includes the single three-cycle pause. It ranges99.9803–99.9817%. The inclusive denominator matches the issue's convention; the raw JSON also retains the repository's count/(last-first) convention for comparison. These are per-port enqueue rates in an incomplete run, not completed useful FLOPs/cycle or whole-GEMM utilization. Enqueue timing can lead the MMU consumer by the shallow pipeline; it does not prove every queued tile was computed.

## Current blocker

The run failed on chip10 at cycle17301 with `ERROR: BinaryMap received inputs with different stop tokens`: A carried physical/logical stops7/4, W6/0. Chip10 had emitted all16384 A tiles, while the other nodes were interrupted after15264–16352 outputs. This failed run has no valid completion-cycle result. The stop-token mismatch must be resolved and the full run revalidated before publishing achieved hardware utilization. The issue67 singleton replay cap does not explain the observed failure or the startup latency spread.

Exact per-node gaps, rates and raw-log location are recorded in `issue67-mintraffic-gaps.json`. No hardware was built or rerun, and no production sources were modified for this comparison.
