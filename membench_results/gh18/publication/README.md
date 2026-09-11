# PMU throughput improvements for issue #18

The latest change combines on-chip reclamation with eviction-list unlinking when pending updates are clear, and forwards newly accepted ordinary chunk references into terminal read issuance. Profiling showed that these operations accounted for substantial short-stream idle time.

Full-fabric N2/limit20 read throughput improves .533333→.761905 and stores .571429→.711111; N1/limit20 reads improve .262295→.390244. A fresh 58-case short sweep passes in 204.6 seconds with up to14 simulations in parallel. Of80 target rates,14 improve,62 are unchanged and4 regress slightly; the largest sweep regression is1.64%. Together with the earlier focused gate,68 distinct full-fabric cases pass. There are also41 small-fabric payload cases and3 backpressure tests. The full linear layer was not rerun in this increment.

[Complete short-sweep comparison](../short-profile/cleanup/attempt2/short-sweep/README.md), [profiling report](../short-profile/README.md), and [full-fabric PDF](../throughput-assessment/throughput.pdf) document the results and limitations. The new provenance is in [checkpoint.json](../short-profile/cleanup/attempt2/checkpoint.json) and [full-build-status.json](../short-profile/cleanup/attempt2/full-build-status.json). Older provenance and representative traces below describe the preceding checkpoint, not this source revision. Large raw waveforms and experiment builds remain local; compact results and new representative traces are included.

# Previous checkpoint: c0b4164a

The accepted implementation pipelines local reads and retirement, prefetches upcoming chunk references, and overlaps ordinary first-tile storage with metadata cleanup. Accumulation drains avoid an unnecessary cooldown when no link update remains pending. Correctness fixes cover token retirement and End classification, accumulation bookkeeping, and retile continuation across local and neighboring storage.

[Full-fabric before/after graphs and per-point tables](../throughput-assessment/throughput.pdf) compare the issue-opening source (`8431eacc` plus its recorded reproduction patch) with the newest passing measurement at each size. Blue is store, orange is read, dotted is original, solid is current. Each table row names its measured revision. Older passing points are retained where the newest large-case run exceeded its wall-clock budget; timeout markers and raw outcomes remain explicit. Those timeout reruns are deferred.

Selected accepted full-fabric results, in data flits/cycle:

| Case | Original | Current |
|---|---:|---:|
| Baseline N128, limit2, store | .480864 | .999268 |
| Baseline N128, limit2, read | .421269 | 1.000000 |
| Baseline N2, limit2, store | .306220 | .441379 |
| Baseline N2, limit2, read | .290909 | .467153 |

The accepted accumulation cooldown increment raised chunk-accumulation N2 stores from .351648 to .520325. Baseline N8 reads reach1.0 at limit2; N4 reads reach1.0 at limit20. Repeat N128 reads reach.994235. Resident retile N32 reads reach.898246 linear-to-blocked and.891986 blocked-to-linear.

Short streams still expose control overhead. Larger repeat streams retain data for all replay passes, increasing their local-memory footprint: the N256 trace includes18.75% of output tiles from a neighboring on-chip PMU and reads at.72363. Retile alternates filling and reading within its available head capacity; larger distributed cases incur additional gaps. These are measured limitations, not proofs of optimality. The issue's original universal >.9 requirement is not claimed as satisfied.

## Validation and provenance

- The source fingerprint on this branch exactly matches the accepted full simulator's recorded source. Source and binary hashes are in provenance.json.
- The Python measurement and payload-oracle harness passes32 tests.
- Fresh runs of the accepted ordinary/backpressure, accumulation/backpressure and repeat binaries pass their exact output and End checks; logs are in this directory.
- The full benchmark records payload checks, counts, timing endpoints and simulator/harness fingerprints for each passing point. Original-hardware failures and current timeouts are recorded in the retained progress files.
- Two subsequent lookahead-bypass experiments regressed throughput and were rejected; neither is included in the branch hardware.
- The PMU checks are exact payload checks. The higher-level linear-layer timing simulator contains placeholder arithmetic and is not an independent numerical neural-network oracle.

## Reproduction

See ../../../membench.md for toolchain and fresh-checkout setup. Build the full simulator once, then use membench.py --system full --mode MODE --storage-limit LIMIT --output OUTPUT --no-plots --jobs 14. Modes baseline, accum_chunk, accum_group and repeat use N=1..1024 by powers of two, at limits2 and20. Retile modes retile_l2b and retile_b2l use limit20 and --point N for N=2,4,8,16,32,64,128,256. Retile512 stress cases were explicitly excluded. Do not use an old simulator after changing hardware.

The unchanged metric is count / (last_data_cycle - first_data_cycle), separately for each port over the entire stream, including inter-chunk gaps. Accumulation graphs show store only. The horizontal reference remains.9.

Rebuild the PDF with python3 membench_results/gh18/throughput-assessment/plot.py (requires matplotlib). All its JSON inputs are included. Representative compressed traces are retained here; other traces are reproducible rather than committing the entire multi-gigabyte experiment workspace.

See [bug summary](BUGS.md), [publication provenance](provenance.json), and [file manifest](manifest.json).
