# New-PMU performance experiments

All rows use upstream `04c0010c`, YX credit returns, four-entry return-credit FIFOs, experimental fall-through internal stages, and bypassed aggregate chiplet-side throttling. Each physical mesh direction still carries at most one flit per cycle.

| Arm | Credits | Cycles | KV104 reads/cycle | KV120 reads/cycle |
| --- | ---: | ---: | ---: | ---: |
| pool-compiler48-scan-profile | 48 | 22,942 | 0.8536 | 0.8540 |
| pool-compiler48-split-profile | 48 | 23,000 | 0.8180 | 0.8168 |
| pool-kvp-stage-credit4-48 | 48 | 23,158 | 0.9146 | 0.9144 |
| pool-empty-site-grant-fair48 | 48 | 23,490 | 0.8066 | 0.8062 |
| pool-empty-site-vc-ready48 | 48 | 23,532 | 0.8058 | 0.8054 |
| pool-empty-site-endfix48 | 48 | 23,626 | 0.8042 | 0.8040 |
| pool-max-operand-short | 48 | 23,851 | 0.7776 | 0.7782 |
| pool-max-operand-short-grant-fair | 48 | 23,933 | 0.7956 | 0.7968 |
| pool-compiler48-side-output | 48 | 24,463 | 0.7932 | 0.7934 |
| pool-dependency-profile | 48 | 24,692 | 0.7358 | 0.7632 |
| pool-dependency-vc-ready | 48 | 24,741 | 0.7172 | 0.7454 |
| pool-empty-site-output16-48 | 48 | 24,964 | 0.7288 | 0.7472 |
| pool-compiler48-split-fork-profile | 48 | 25,293 | 0.7592 | 0.7874 |
| pool-measured-flow-stage-credit4-48 | 48 | 25,355 | 0.7226 | 0.7234 |
| pool-dependency-endfix | 48 | 26,061 | 0.7510 | 0.7750 |
| pool-score-chain-repack-profile | 48 | 26,273 | 0.7438 | 0.7432 |
| pool-compiler48-max-fork | 48 | 35,603 | 0.4964 | 0.4962 |
| pool-score-chain-repack | 48 | 36,595 | 0.4672 | 0.4680 |
| pool-kvp-credit14-repack-profile | 14 | 36,184 | 0.5158 | 0.5162 |
| pool-kvp-stage-credit4-14 | 14 | 40,415 | 0.4366 | 0.4378 |
| pool-kvp-credit14-empty-profile | 14 | 42,651 | 0.4120 | 0.4108 |
| pool-kvp-credit14-repack | 14 | 50,327 | 0.3420 | 0.3400 |
| pool-kvp-credit14-compact | 14 | 69,347 | 0.2386 | 0.2380 |

Rates use the same cycle window, 10,000–15,000. Every listed run passed full drain and has exactly 15,104 issues, responses, and outputs plus one End per KV reader. Tensor arithmetic is mocked; these are control, metadata, and count checks, not numerical attention validation.

## Established limits

- The original 14-credit placement saturates channel 489 at a 32-cycle RTT, with zero destination waiting: 14/32 = 0.4375, matching its measured rate.
- Repacking and placement raise 14-credit throughput to about 0.516. Channel 618 then has zero destination waiting and a 26-cycle RTT, giving a 14/26 = 0.5385 ceiling.
- On the compiler-generated 48-credit graph, a focused swap shortening the sum-scan side output improves 0.723 to 0.793. Broader scan-aware placement reaches 0.854.
- The attempted max-scan rearrangement regresses to 0.496: an unrelated full-rate unary packed with the Select moves too, making channels 594 and 598 share a saturated link.
- Compacting a CU row likewise performs poorly when multiple channels share directional links. Shorter distances alone do not solve bandwidth.

## Compiler and validation status

Profile-guided placement now considers unused compatible sites. All seven targeted tests pass, including the regression that fails on the prior implementation. A fresh compiled workload improves estimated peak link demand from 1.499 to 1.022; its validated run reaches 0.8042/0.8040 reads per cycle after fixing a separate PMU End-retirement race (PR #59).

The manual configuration meets the >0.9 target at 48 credits. The compiler-generated and 14-credit configurations have not yet met that target. Splitting the unrelated unary out of the scan group is under investigation. The earlier 14-credit repacking also creates a nonconvex logical group; its hardware completion does not establish that the compiler should generally permit such grouping.

## Pending validation

- pool-empty-site-compiler48: FAIL; no completed count-validation artifact yet.

## Latest controlled experiments

Increasing final group-output buffering from 2 to 16 entries regressed compiler-placement reader rates to 0.7288/0.7472. Shortening a delayed operand path by two whole-site swaps also regressed to 0.7776/0.7782, exposing large offered-with-credit stalls on the max-scan side output. Neither experiment is a validated throughput fix.

Router microbenchmarks expose biased VC service (192/64 rather than 128/128) and complete transit starvation under clock-driven priority. Experimental grant-based VC and local/transit priorities pass 24 directional/VC/backpressure cases plus data-XY and credit-YX routing regressions. The unchanged-placement full replay reaches 0.8066/0.8062, versus 0.8042/0.8040 before. The shorter-operand replay with fair arbitration reaches 0.7956/0.7968. These runs pass full counts/drain but remain below target; see arbitration-comparison.json and router-service-validation.json.

See `replay-once-and-scan-progress.md` for earlier routing, replay elimination, stage-FIFO, return-credit FIFO, and PMU integration controls.
