# How "utilization" is computed, exactly

Every bandwidth number in `BASELINE_STATS.md` comes from `scripts/hbm_util.py`
reading the `[OC_CREDIT]` counters. This is the definition, traced to the BSV.

## 1. The counters (`ModernHeteroSystem.bsv:243-263`)

A rule fires EVERY cycle and, for each off-chip credit client `j`:

```bsv
Bool rw = readReg(oc_rd_want[j]);            // this client wants a read
Bool rg = oc_hub.read_granted(j);            // the arbiter granted it
if (rw && !rg) rd_s = rd_s + 1;              // wanted, denied  -> rd_stalls
if (rg)        rd_g = rd_g + 1;              // granted         -> rd_grants
```

The totals are cumulative and `$display`ed every 1024 cycles. So:

- **`rd_grants`** = the number of **(client, cycle) pairs in which a read was
  granted**. It is NOT a byte count and NOT a request count -- it is grant-cycles
  summed across clients.
- **`rd_stalls`** = (client, cycle) pairs where a client wanted a read and the
  arbiter denied it.

`hbm_util.py` takes the LAST `[OC_CREDIT]` line, so the figures are end-of-run
cumulative.

## 2. The peak, and why the denominator is 2

`ModernHeteroSystemImports.bsv:14`:

```bsv
typedef 2 OFFCHIP_READ_REFILL_PER_CYCLE;
```

The off-chip hub is a token-bucket arbiter refilled with **2 read credits per
cycle**. Each granted read consumes one credit. So the sustainable ceiling is
2 grants/cycle, and:

```
read util    = rd_grants / (2 * cycles)
read stall % = rd_stalls / (rd_grants + rd_stalls)
```

`read util` is "what fraction of the available read bandwidth did we actually
consume". `read stall %` is "of all the read attempts made, what fraction were
denied" -- a pressure metric, NOT a fraction of cycles.

Because the bucket has a max (`OFFCHIP_READ_BUCKET_MAX`), grants can burst above
2 in a single cycle, but the long-run average cannot exceed 2/cycle, so
`read util` is bounded by 100% over a full run.

## 3. Why `rd_grants` is not a work metric

Two configurations doing the SAME work can have very different `rd_grants`,
because it counts memory traffic, not useful computation. Measured: at scale 2,
FA C=1 issued 185,378 read grants against naive's 98,000 for the same 1,679 KV
tiles. So always normalise:

- **`cyc/KV tile`** -- the scan loop's effective initiation interval. Each KV
  tile is one scan step, so this is the real efficiency metric.
- **`reads/KV tile`** -- off-chip traffic per unit of work. This is what exposed
  flash decoding overtaking naive on memory at scale 2 (52.6 vs 58.4).

`read util` alone is misleading: it is `reads/(2*cycles)`, so a configuration that
gets FASTER *and* reads LESS can show a LOWER utilization while being strictly
better. That is exactly what FA C=4 does versus FA C=8 at scale 2 (40.6% vs
45.7%, but 111,977 cycles vs 114,122 and 52.6 vs 58.5 reads/tile).

## 4. What is NOT a bandwidth measurement

- **`IO-tile egress`** (also printed by `hbm_util.py`) is NOT HBM traffic. It
  counts interconnect flits touching IO tiles, which includes synthesized reader
  payloads. It exceeded the 2 tiles/cycle peak at scale 2 (2.686 and 3.056
  tiles/cyc) -- the artifact `BASELINE_STATS.md` section 6.4 warns about. Only
  `OC_CREDIT` measures memory.
- **`wr_grants` is always 21**, because KVWrite is stubbed to printers (issue
  #4). Write traffic is absent from every measurement in this project.
- **Never line-count the log for these values.** `grep -c 'rd_grant'` returns the
  number of `[OC_CREDIT]` lines, not the counter. Doing that once produced
  `rd_grants == rd_stalls == wr_grants` (180/72/66) and a wrong conclusion.
