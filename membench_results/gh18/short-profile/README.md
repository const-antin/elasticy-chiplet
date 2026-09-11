# Short-stream profiling

Accepted hardware: pushed commit `c0b4164a`, simulator `build/gh18-credit-admission/build/bin/mkPMUSmallFabric_b_sim`. The validated combined candidate is now copied into root `src/SMU/BSV_PMU.bsv`; the accepted starting source is retained in `cleanup/attempt2/accepted-before-BSV_PMU.bsv`.

## Non-perturbing waveform measurements

Eight existing small-fabric programs were rerun with waveform dumping: ordinary N=1/2/4/8, storage limits2/20. Every run passes the original ordered-payload checker and exactly matches both published small-fabric timing windows. No instrumentation, hardware source edit, rebuild or schedule change is involved.

`run_profiles.py` reproduces the runs, `parse_vcd.py` extracts selected state/handshake signals, and `account_stores.py` / `account_reads.py` account for each cycle. Per-case JSON files retain every assigned cycle, not just totals. The waveform combinational handshake at dump time c corresponds to the action logged at c+1; the scripts verify this alignment against every actual store. Each successful read request is verified to reach the printer exactly three cycles later.

Counts below use inclusive first-to-last **PMU accepted-store** cycles. These differ from the PDF's upstream input timing window, which can include buffered input ahead of PMU acceptance. Read counts use the request window; the fixed three-cycle delay preserves its idle slots at the printer. Categories partition the window; overlapping blockers are assigned by the documented priority, so the table does not claim that removing one blocker alone removes every associated idle cycle.

| N / limit | Stores | Credit blocked | Input unavailable/presentation | Cooldown | Token output pending | Deallocation | Eviction-list removal |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 / 2 |32|79|2|12|0|2|18|
| 1 / 20 |32|0|1|30|7|21|21|
| 2 / 2 |64|73|4|0|0|3|4|
| 2 / 20 |64|0|4|0|3|31|31|
| 4 / 2 |128|35|4|0|0|3|1|
| 4 / 20 |128|0|4|0|0|2|1|
| 8 / 2 |256|7|4|0|0|0|0|
| 8 / 20 |256|0|4|0|0|0|0|

| N / limit | Reads issued | Next reference unavailable | Reference acceptance cycle | Queued-reference handoff | Data-end-token priority |
|---|---:|---:|---:|---:|---:|
| 1 / 2 |32|28|25|50|1|
| 1 / 20 |32|0|0|90|1|
| 2 / 2 |64|31|11|31|1|
| 2 / 20 |64|48|3|6|0|
| 4 / 2 |128|3|2|26|1|
| 4 / 20 |128|0|0|0|1|
| 8 / 2 |256|0|0|0|1|
| 8 / 20 |256|0|0|0|1|

There are no unattributed cycles in these windows. At N2/limit20,62 of69 idle PMU-store cycles occur with input, credit and an address ready, while deallocation or eviction-list removal blocks the store. The source has a head-link metadata write during free and an eviction-list update during removal. N2's terminal store also writes head-link metadata and inserts an eviction-list entry. Prefetching the next address cannot remove those metadata-port conflicts.

At N1/limit20,90 read idle cycles have a queued reference: the one-tile chunk's request and next-token acceptance coincide, the existing issue-time lookahead misses it, and the read waits for output retirement. This is a separate bottleneck. Increasing read speed can expose more reclamation interference on stores; independent phase tests are needed before claiming a throughput ceiling.

## Independent phase fixture

The final fixture drives the PMU's commit interfaces directly, removing the RMU credit gate and routing loop for this saturation diagnostic. It tests32 chunks with preloaded versus live token return, and ordinary reclamation versus retaining the first31 chunks. The final reference still frees its chunk and closes the stream. Every payload, boundary stop level, reference count and output end is checked. All16 cases pass. Source and results are under `isolated/`.

| N | Preloaded read, free | Live read, free | Live read, retain earlier chunks |
|---|---:|---:|---:|
|1|.2581|.2623|.2623|
|2|1.0159|.5378|.9552|
|4|1.0079|.9771|.9771|
|8|1.0039|.9884|.9884|

Values slightly above1 use count/(last-first); they mean consecutive one-tile-per-cycle transfers, not more than one transfer per cycle. Preloaded store throughput is consecutive from N2 upward; N1 requires alternate cycles. N2 can read at full bandwidth when preloaded, and removing intermediate reclamation nearly doubles its live throughput. N1 remains limited by chunk handoff even with data and references ready.

Earlier RMU-based fixture attempts are rejected and archived as `isolated-initial-invalid` and `isolated-rmu-invalid`. The first introduced output FIFO scheduling throttling; the latter was incompatible with the wrapper's FIFO scheduling assumptions and failed payload/completion checks. Neither supplies evidence for hardware throughput or correctness. The final direct-interface fixture avoids those wrapper changes entirely.

## Targeted experiment

`build/gh18-cleanup-fuse` combines on-chip physical-set reclamation and eviction-list unlinking when the removal queue, patch queue and overflow slot are empty. It retains the original path otherwise and preserves the metadata clear and linked-list updates. This targets the measured two-cycle reclamation sequence without dropping lifecycle operations. Results will be recorded under `cleanup/attempt1`. No change is promoted without performance and correctness checks.

The first cleanup candidate passes37 small-fabric payload cases. At N2/limit20 read rises .533333->.761905 and upstream store .571429->.711111. At N2/limit2 read rises .467153->.470588, upstream store unchanged. The wider matrix exposes small short-case regressions, including N4/limit2 read .805031->.790123; these are retained in the comparison rather than hidden. Repeat, accumulation, larger ordinary and retile controls retain their rates.

A waveform rerun confirms32 fused reclamations per N2 case. Within the PMU store window at limit20, reclamation-blocked idle cycles fall62->22 and total idle69->29. At limit2, reclamation idle falls7->1 but credit-blocked idle rises73->77; the credit window becomes dominant. Per-cycle totals and profile logs are under `cleanup/attempt1/profile-*`.

A second candidate combines fused reclamation with the previously measured same-cycle terminal-request token bypass. The profiling identifies a reason to retest that combination: freeing storage no longer occupies a separate unlink cycle. It is frozen in `build/gh18-cleanup-handoff` for full-fabric verification. All 41 distinct small-fabric cases pass ordered payload and completion checks, as do three focused backpressure tests (ordinary, repeat and accumulation).


## Combined candidate: small-fabric results

These compare against the accepted hardware at the start of this profiling round, not the original issue-opening hardware. Rates use the benchmark upstream-store / downstream-read windows.

| Ordinary case | Store before | Store candidate | Read before | Read candidate |
|---|---:|---:|---:|---:|
| N1 / limit2 | .238806 | .248062 | .237037 | .253968 |
| N1 / limit20 | .313725 | .376471 | .262295 | .390244 |
| N2 / limit2 | .441379 | .441379 | .467153 | .481203 |
| N2 / limit20 | .571429 | .711111 | .533333 | .761905 |
| N4 / limit2 | .752941 | .748538 | .805031 | .805031 |
| N4 / limit20 | .955224 | .977099 | 1.000000 | 1.000000 |

The N4/limit2 upstream store window gains one idle cycle. The internal-loop N4 diagnostic also loses slightly: store .825806→.810127 and read .771084→.766467. Larger ordinary, repeat, accumulation and retile controls in the comparison retain their rates. Additional N256 ordinary/repeat and N128 retile cases pass; these small-fabric larger cases can spill and are correctness controls, not substitutes for full-fabric measurements.

`cleanup/attempt2/checkpoint.json` and `source-checkpoint.tar.gz` preserve the exact candidate before the full build. The PMU SHA256 is `685bd8da0f3cfc95357f6deb42b0fb661ffd8564a26541b3aabc4b9d20dd0c1f`. Full build state is in `cleanup/attempt2/full-build-status.json`; the prepared 26-case gate writes `full-progress.json` and `full/`. The main throughput PDF will only receive measured full-fabric points.


## Candidate waveform cross-check

Four further N1/N2 waveform runs reproduce candidate payloads and timing windows exactly (`cleanup/attempt2/profile`). All PMU-store-window cycles remain attributed. At N2/limit20, cleanup stalls fall from 62 to 22 cycles; total store idle falls from 69 to 29. At N2/limit2, cleanup stalls fall from 7 to 1 but credit stalls rise from 73 to 77, masking most of the gain. At N1/limit20, cleanup stalls fall from 42 to 22, while 30 cooldown cycles remain.

The candidate's N1/limit20 queued-reference request stalls fall from 90 to 42. Unlike the original waveform, the higher-admission candidate sometimes buffers reads: request-to-printer latency ranges from 3–8 cycles at N1/limit20 and 3–10 at N2/limit20. Consequently its request idle counts must not be presented as an exact attribution of printer idle cycles. The parser explicitly records that latency distribution. Both limit2 cases still have a fixed three-cycle request-to-output latency. No payload errors were found.


## Full-fabric verification

The frozen candidate compiled successfully in 1091 seconds (18.2 minutes), full simulator SHA256 `911d64c78467c6995da5f58d6dd230d9501624254830a0260aae66f524fcddc3`. The initial 26-case batch passed 24 cases; the two N128 repeat controls continued making progress but exceeded the 300-second wall-clock limit. Their logs are retained as `simulation-timeout-300s.log`, and only those two controls are being retried with a 600-second limit and two workers. This is not a rerun of the previously deferred N512/N1024 sweep timeouts.

All initial 24 passing full-fabric cases match their candidate small-fabric timing dictionaries exactly. Source fingerprints and full comparison details are recorded in `cleanup/attempt2/full-progress.json` and `full-comparison.json`. The original accepted full-fabric timings supply the before column.


Both N128 repeat retries passed, with throughput .994235 unchanged from the accepted hardware. Final result: **26/26 full-fabric cases pass**, all 26 timing dictionaries exactly match the candidate small-fabric results. The compared full-fabric rates retain only the three small N4 regressions listed above; repeat, accumulation, retile and larger ordinary controls are unchanged. No full linear-layer rerun or complete sweep was performed in this round. The measured PMU source has been copied into root, with `promotion.json` recording its identity. The validated source, compact evidence and graphs are included in this publication update.


## Completed short full-fabric sweep

A subsequent 58-case fresh full-fabric sweep covers all main modes through N32 (retile starts at N2), with both storage limits where applicable. All passed in 204.6 seconds, using up to 14 concurrent simulations; there were no timeouts. See `cleanup/attempt2/short-sweep/README.md` for all 80 target-rate comparisons. Across this sweep and the earlier controls, 68 distinct full-fabric cases have now passed on the candidate.

The broader coverage adds N1 chunk-accumulation store gains (.313725→.410256 at both limits) and short linear-to-blocked retile gains (N2 read .496124→.598131; N4 read .766467→.805031). It also identifies small regressions not covered by the earlier retile N32 control: linear-to-blocked N8 store/read fall about1.6%; blocked-to-linear N4 stores fall0.74%, reads unchanged. Ordinary N4/limit2 still loses one store cycle. Repeat, group accumulation and the remaining tested rates are unchanged or improved.
