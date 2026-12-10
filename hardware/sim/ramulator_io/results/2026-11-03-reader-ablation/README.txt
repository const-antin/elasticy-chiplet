Reader-count ablation — 2026-11-03
=================================

Outcome: the two-reader throughput gap was frontend-induced and is closed.
All numbers below use one HBM3_6400 stack, 1 GHz fabric, real BSV, BF16 traffic
sizes (512-byte tiles / 32-byte bursts), equal aggregate bytes, FRFCFS, and
unchanged AllBank refresh. Exclude the same 256-cycle tag initialization.
These are synthetic reader microbenchmarks, not a full-layer measurement or
BF16 arithmetic proof. The complete accepted address set is unchanged.

                          2 readers        4 readers
64 MiB baseline           630.936 GB/s      701.198 GB/s
64 MiB fair endpoint      640.162 GB/s      709.224 GB/s
64 MiB both fixes         711.148 GB/s      710.515 GB/s
256 MiB baseline          628.313 GB/s      699.176 GB/s
256 MiB both fixes        711.853 GB/s      711.774 GB/s

The 256 MiB two-reader case falls from 427232 to 377094 cycles (+13.30% GB/s).
Each 256 MiB case accepts/completes exactly 8388608 physical bursts.
Additional 1/8/16-reader results are in results.json. Single-reader throughput
remains 474.645 GB/s; 8/16 readers reach 709.143/711.536 GB/s at 256 MiB.

Root causes and causal checks
-----------------------------
1. Shared-controller admission fairness:
   The old endpoint called ramio_send on PC0 before PC1, every cycle. The pair
   shares one finite controller input queue. Newly available queue slots could
   consistently go to PC0. The fix uses one grant-driven round-robin priority
   bit per controller. Both may issue in a cycle; an idle PC withholds nothing.
   Priority advances on accepted work, not clock parity.

   A deterministic mock with one slot opening every FOUR cycles reproduces
   256:0 grants in the old endpoint and 128:128 after the fix. Lone-PC cases
   each retain all 256 opportunities. This test is not an HBM timing model.

   Fully saturated direct Ramulator injection improves from 379.880 to
   712.234 GB/s with grant-driven fairness at 64 MiB. These are not BSV rates:
   the finite BSV window incidentally changes admission competition.

2. Completion-slot bank coupling (the dominant residual two-reader gap):
   There are two 128-slot free lists and two retirement ports, not one pool.
   Always allocating bank 0 first can bind two active readers to separate
   banks. Uneven completion/ordered retirement strands otherwise usable tags.
   Alternate which bank is considered first after successful allocation.
   Keep 256 total slots, four guaranteed slots per reader, and all existing
   bounded queues, ordering and backpressure behavior.

   In a direct reference with physical inactive-reader reservations, adding
   fixed banking gives 656.765 vs 707.146 GB/s (2 vs 4). Rotating banks gives
   712.098 vs 712.764. Real BSV confirms the improvement above.

3. Raw arbitration capacity is sufficient:
   The old BSV with a diagnostic fixed-64-cycle ideal memory delivers the same
   1022.970 GB/s with 2 and 4 readers. This removes DRAM timing and is NOT an
   HBM result. At fixed 128-cycle ideal latency the finite window does matter.

4. Simply enlarging Ramulator's controller queue does not fix the frontend:
   Fixed old BSV at 64 MiB, queue 128 -> 256: two readers 630.936 -> 646.365;
   four readers 701.198 -> 706.900 GB/s. Production stays at queue 128.

5. Access order is a separate issue:
   Replaying the old two/four-reader within-lane address orders with fair
   direct admission gives 708.550/709.606 GB/s with clock-alternating priority.
   The small pairwise reordering did not explain the original large gap.
   Arbitrary other address patterns are NOT guaranteed equal throughput.
   A C++-reference diagnostic using separate aligned contiguous regions yields
   much lower throughput, and four can be slower than two. Those results are
   reference-only, not new BSV results; this check illustrates layout sensitivity.

Storage/architecture
--------------------
No buffer-capacity increase, HBM timing relaxation, link change or new reads.
Added control state: 16 endpoint priority bits + one allocation-bank bit, plus
selection muxing. No synthesized area/timing claim. Interconnect depth-20 and
20 connections per physical link are preserved. Only the IO frontend changes.
The direct reference now has fair admission and accounts for all 16 physical
readers' reservations. It remains an independent, unbanked comparator, not a
cycle-exact copy of the BSV frontend.

Validation
----------
- 64/256 MiB real BSV runs: 1/2/4/8/16 readers, exact burst/return counts, ordered
  response address/cookie assertions, all complete.
- Separate 8 MiB address traces: 2 and 4 readers each issue every 32-byte
  address exactly once: 262144 unique, zero duplicate, zero missing.
  address-audit.json records counts and trace hashes.
- Admission fairness regression is now part of the source-bound full-layer gate.
- qualification/ contains the final integration gate and logs when complete.
- No full layer was rerun as part of this ablation.

Compiler memory
---------------
The 16-reader BSV elaboration reached approximately 25 GiB RSS in the candidate
build. The redundant verification rebuild was terminated after user-reported
memory pressure. The completed candidate was retained. Exact source-byte
identity was checked, then its compiled module was relinked against the
canonical bridge (without diagnostic counters) for qualification. See the
build-cache provenance. Test runner defaults now cap GHC heap to 4 GiB and
--reuse-bsv verifies source and executable hashes before skipping compilation.
A cold 16-reader elaboration may hit that conservative cap: use a suitable
remote machine / explicit GHCRTS budget; do not silently uncap the local build.

Reproduction
------------
From this directory:
  python3 reproduce.py --ramulator /path/to/pinned/ramulator --out /tmp/reader-ablation
This builds baseline / endpoint-only / both fixes from saved sources and runs
2/4 readers at 64/256 MiB. Use --stages both --readers 1 2 4 8 16 to run all counts.
The cold 16-reader build needs substantial RAM; see the compiler note above.
Sources/config hashes are in results.json; baseline prior results remain in
../2026-11-03-large-transfer/. All paths are configurable; no network fetch is
performed by reproduce.py. The diagnostic/ sources are separate ablations.
