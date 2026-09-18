# Efficiency findings (2026-08-27)

## HBM: you are DEMAND-bound, not bandwidth-bound
Off-chip credits model real HBM and are a valid baseline -- do NOT raise them.
Peak = OFFCHIP_READ_REFILL_PER_CYCLE = 2 tiles/cycle. BUCKET_MAX = 2, so unused
bandwidth cannot be banked: an idle cycle is lost permanently.

naive @ HEAD+knob, 34,690 cycles (measured, per-1024-cycle windows):
  read utilization : 61.1% mean, 62.6% median, p10 55.2%, p90 67.5%
                     26/33 windows in 60-69% -> a SUSTAINED ceiling, not bursty
  rd_grants 41,326 / 33,792 cyc = 1.22 /cycle
  rd_stalls 11,987 / 33,792 cyc = 0.35 /cycle
  total demand = 1.58 /cycle vs supply 2.0  ->  only 79% of peak is even REQUESTED

  gap breakdown:  21% demand shortfall  +  18% intra-cycle contention
  => scheduling alone cannot exceed 79%. Need more outstanding reads.

Caveats: wr_grants=21 (KVWrite stubbed to printers, issue #4) so write traffic is
absent; AR_Linear/KVRead synthesize data (no $fopen) so IO-tile flit counts are
NOT HBM traffic -- only OC_CREDIT counters are.

## PMU II is the upstream lever (test/PMUIssue17IITest.bsv)
    II = 1 + 3/n      n = tiles per closed set = product of dims at rank <= 1
      n=2 -> 2.496 (decode layer's shape)   n=4 -> 1.738   n=8 -> 1.368
Within a set the read path is already a true II=1. The 3 cycles are a FIXED
per-set bubble, so larger n amortizes it. Interconnect is NOT implicated (the
harness loops the token back and still reproduces 2.5).

Bubble breakdown, all from two structural facts:
  T+0  load issue and tile hand-out are FUSED via rg_next_to_dequeue (a single
       read cursor Valid for the whole set), so loads cannot run ahead into
       set k+1 while set k drains.                                    1 cycle
  T+2  mem_nk is a plain RegFile with ONE write port, so
       drain_pending_ack_dealloc `preempts phase7_store` and blocks
       phase8_issue_load_req -- one store AND one load issue lost.    1 cycle
  ...  ISSUE -> LOAD RSP -> DATA_OUT BRAM pipeline drains at the set
       boundary, same cause as T+0.                                   1 cycle
Write path floor is 1 + 1/n (rg_emit_cooldown, again the single mem_nk port).

Confirmed history: elasticy 74bc04e took II 2.5 -> mean 2.0 and reported
"naive 34,896 and FA 155,893 both complete, FA 214/214 end tokens".
Measured today: 40,369 (II 2.5) -> 34,828 (II 2.0), i.e. -13.7%.

## Consequence for strategy
head_dim=16 sits at the WORST point of the II curve (n=2). Do not tune it for
its own sake: measure it, explain it with II = 1 + 3/n, and let the scaled
configs carry the efficiency argument. head_dim=128 (needed for num_contexts>1
and Scan interleaving) raises n, which lowers II, which raises throughput, which
raises HBM demand off the 1.58/cycle ceiling. The interleaving story and the
utilization story are the same lever.

To reach II=1: give mem_nk a second write port, and unfuse load issue from tile
hand-out so loads can run ahead into set k+1.
