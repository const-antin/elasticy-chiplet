Bounded IO reordering + HBM3 per-bank refresh — 2026-11-03
=======================================================

Scope: real BSV IO read fabric with 16 physical reader ports, one isolated
Ramulator HBM3_6400 stack, 1 GHz fabric, 512-byte BF16 tile transfers, 32-byte
physical bursts. Synthetic streams with ordered address/cookie checking.
This is NOT a full-layer run or a BF16 numerical layer validation.

Defaults now select HBM34PerBankRefresh and bank/column/SID ordering. FRFCFS,
DRAM timing values, 128-entry controller read queues, 256 shared in-flight
slots, four reserved slots per physical reader and 256 per-reader return
reservations remain unchanged. All-bank refresh and the old bank/SID/column
ordering remain explicit CLI choices. PMUs/spill/write modeling is unchanged;
interconnect depth-20 and 20 connections per physical link are untouched.

Final 256 MiB aggregate transfer, equal bytes at each reader count:
  readers     cycles       GB/s       % of nominal 819.2 GB/s
     1        546466       491.221           59.96
     2        333237       805.539           98.33
     4        333170       805.701           98.35
     8        330885       811.265           99.03
    16        330880       811.277           99.03
Each run accepts and returns exactly 8388608 bursts. The same 256-cycle tag
initialization is excluded from rates. A single reader has a one-tile/cycle
issue limit (512 GB/s), so it cannot fill an 819.2 GB/s stack by itself.
The model's rounded 312 ps tick implies 820.513 GB/s raw rate; percentages here
use the user's nominal 819.2 GB/s convention. Long-run rates include refresh,
startup and drain after tag initialization. See results.json for 64 MiB too.

Why changing refresh alone was insufficient
------------------------------------------
The original frontend retained a shared tag until its reader's stream head
could retire. Per-bank refresh lets other banks run, but delayed early reads
could leave many later completed reads occupying those shared slots.
With the earlier ordered-release frontend, per-bank refresh measured only
459.770 / 610.192 GB/s for two / four readers at 256 MiB.

The new completion path releases the shared tag when ALL required bursts
complete, and marks the reader's pre-reserved return position complete.
Output still drains in order. Long refresh latency no longer keeps completed
reads in the shared in-flight window. This separates global memory progress
from each reader's ordered stream delivery without enlarging data buffers.

Hardware structure and cost
---------------------------
- Existing 256 shared tags split into two 128-slot banks; rotate allocation
  bank preference, preserving the earlier bank-coupling fix.
- First-needed-lane completion creates exactly one notification per tile.
  Notifications are split by tag bank AND lane, preventing another FIFO-head
  bottleneck between the two completion collectors.
- Two collectors check every required burst's generation tag before release.
  They grant at most one completion per reader per cycle. On a same-reader
  conflict, the losing selector advances independently. Advancing both in
  lockstep was measured to waste one port; the final implementation fixes it.
- Per-reader return-position generation tables separate completion order from
  stream order. Two ready readers can retire per cycle, with no reordering
  visible to the downstream compute fabric.
- Additional raw bookkeeping for 16 readers: pending metadata 8000 B,
  replicated first-lane lookup 1280 B, notification FIFOs 8192 B, per-reader
  returned-generation tables 16384 B, extra return-slot fields 4160 B.
  Sum: 38016 B = 37.125 KiB, plus small counters/arbiters/muxes. This is not a
  synthesized area estimate; RAM implementation and ports add overhead.
- No extra BF16 data capacity is assumed. Data can occupy the existing 256
  reserved return slots per IO reader (128 KiB/reader, 2 MiB at 16 readers).
  The timing model still fetches functional payloads from the backing image
  when delivering them; it is not a synthesized BF16 crossbar/PHY.
- Notification FIFO methods are unguarded because requests already reserved
  capacity. Enqueue asserts against overflow, and dequeue is possible only
  after exposing a nonempty head. This avoids enormous conditional BDPI
  readiness expressions while retaining explicit boundedness checks.

Address distribution and refresh
--------------------------------
The mapping remains bijective: channel, pseudochannel, bank group/bank stay
interleaved; columns are traversed before switching SID. This changes DRAM
placement, not the set of physical byte addresses or logical tensor elements.
The previous ordering remains selectable for comparison.

Real BSV ablation with the final reorder fabric, equal 64 MiB:
                                    2 readers        4 readers
  AllBank, old address order         711.411 GB/s      712.212 GB/s
  AllBank, new address order         733.735 GB/s      733.679 GB/s
  Per-bank, old address order        762.142 GB/s      793.840 GB/s
  Per-bank, new address order        802.047 GB/s      804.557 GB/s
See policy-mapping-ablation/ for logs and archived configurations.

Direct saturated Ramulator tests (64 MiB) reached:
  original order + all-bank refresh     712.234 GB/s
  improved order + all-bank refresh     730.484 GB/s
  original order + per-bank refresh     792.172 GB/s
  improved order + per-bank refresh     817.892 GB/s
  improved order + refresh disabled     819.360 GB/s (DIAGNOSTIC ONLY)
The last row is NOT a proposed production setting. Finite frontend windows
explain why actual two-reader throughput remains slightly below the saturated
feeder. With all-bank refresh, nRFC/nREFI alone is 1120/12480 = 8.97%; reopening
rows and scheduling add overhead. This is a policy cost, not an unavoidable
13% HBM bandwidth tax. Per-bank refresh overlaps refresh with accesses to
other banks. Commercial HBM3 controller support:
https://www.synopsys.com/designware-ip/interface-ip/hbm/hbm3-controller.html

Validation and reproducibility
------------------------------
- Full source/config-bound gate passed with real HBM3 and all five reader counts.
  Equal >=8 MiB transfers force runs beyond the first refresh interval; an
  initial short burst is no longer accepted as sustained throughput evidence.
- Exact burst/return counts and in-order response address/cookie assertions.
- A stalled consumer exceeds the 256-entry return window while the other 15
  readers complete 512 tiles each; all readers subsequently finish.
- Real metadata/tensor payloads, ordering, end tokens, cancellation/reconfigure,
  and full IO wrapper without legacy ideal read credits passed.
- Separate deterministic BSV admission test: fair 128:128 contending grants,
  with 256 grants retained for each single active pseudochannel.
- Address audits: two/four readers each read every burst of an 8 MiB region
  exactly once: 262144 unique, zero duplicate, zero missing. See address-audit/.
- Actual refresh-command audit across all 16 controllers and 1024 banks over
  64 MiB: every bank gets 21–22 REFpb commands; no REFab is issued. The audit
  checks coverage, count/cadence bounds and exact RD totals, and stores trace
  hashes. See qualification/refresh-audit/audit.json.
- The IO-adapter testbench's timeout diagnostic was separated from its clock
  rule. Reading drain counters in the always-firing clock rule caused a
  scheduling cycle that could suppress the consumer; the new watchdog fires
  only on timeout. This was a testbench issue, not an ignored hardware failure.

Compiler memory: cold 16-reader elaboration required more than the conservative
4 GiB heap default. The completed build used GHCRTS='-M8G -K3G -A16M -c0'.
The heap stayed capped; the earlier uncapped ~25 GiB RSS compile was not repeated.
The large stack allowance is a ceiling, not a preallocation. --reuse-bsv checks
source and executable hashes. Larger heap budgets must be selected explicitly.

From this directory, using the saved source version in the worktree:
  GHCRTS='-M8G -K3G -A16M -c0' python3 reproduce.py \
    --ramulator /path/to/pinned/ramulator --out /tmp/reorder-reproduction
The driver checks source identity, requalifies, repeats 64/256 MiB tests for
1/2/4/8/16 readers, and audits addresses. Requires BSC and the pinned Ramulator
library. source/ preserves the files bound into the gate. No push was made.
