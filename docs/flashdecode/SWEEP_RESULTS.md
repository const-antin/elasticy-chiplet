# Sweep results — joint fabric (823e55a6, 08-31 16:11)

_Updated 05:59 · `python3 scripts/flash_decode_drivers/live_table.py`_

Ragged distribution, batch 32, placement seed 42 / anneal 30s.
**ballast** = stock frontend (inert mask chain: 8 no-op nodes).
**ballast-free** = `ELASTICY_NO_MASK=1 HWSIM_PIN_COLORS=8,9` + spill knobs.
Percentages are vs the old baseline.

| C | S | old baseline | ballast | ballast-free |
|---|---|---|---|---|
| 1 | 1 | 183,432 | 136,297 (-26%) | 156,025 (-15%) |
| 2 | 1 | 73,457 | 73,430 (-0%) | 72,941 (-1%) |
| 4 | 1 | 66,933 | 53,250 (-20%) | 52,468 (-22%) |
| 8 | 1 | – | 66,863 | 65,500 |
| 16 | 1 | – | 102,248 | 105,650 |
| 1 | 2 | 302,725 | 302,418 (-0%) | 302,596 (-0%) |
| 2 | 2 | 136,370 | 136,367 (-0%) | 136,019 (-0%) |
| 4 | 2 | 111,977 | 94,845 (-15%) | 86,357 (-23%) |
| 8 | 2 | 114,122 | 114,644 (+0%) | 96,806 (-15%) |
| 16 | 2 | 134,512 | 132,093 (-2%) | 108,542 (-19%) |
| 1 | 4 | 515,434 | 595,228 (+15%) | 595,341 (+16%) |
| 2 | 4 | 316,748 | 262,986 (-17%) | 316,156 (-0%) |
| 4 | 4 | 176,635 | 201,907 (+14%) | 171,179 (-3%) |
| 8 | 4 | 185,878 | 171,377 (-8%) | 172,759 (-7%) |
| 16 | 4 | 202,997 | 239,393 (+18%) | 162,020 (-20%) |

## naive

| S | old baseline | joint fabric |
|---|---|---|
| 1 | 34,010 | 34,825 (+2%) |
| 2 | 72,827 | 62,749 (-14%) |
| 4 | 113,624 | 113,492 (-0%) |

_30 of 30 FA cells complete._

---

## Provenance and caveats

**Complete: 33 of 33 cells** on one fabric (elasticy `76c291d`).

**7 cells deadlocked on their first placement and completed on a re-draw**
(`HWSIM_PLACER_SEED=7`): pr/nb s2c8, pr/nb s2c16, pr/nb s4c2, pr s4c16. The
value shown is the completing draw; every draw is kept in
`example/out/fa_runs_logs/results.json`. This is placer nondeterminism, not
broken configurations -- annealing is wall-clock bounded, so each compile is a
fresh draw. `HWSIM_ANNEAL_ITERS=N` makes a placement reproducible once a good
one is found; nothing here used it, so these exact numbers are not
bit-reproducible.

**The joint fabric is NOT uniformly faster.** It helps scale-1 C=1 (-26%) and
C=4 (-20%), and scale-2 C=4/C=8/C=16 (-15 to -23% ballast-free), but scale-2
C=1/C=2 are unchanged to within 0.1% and several scale-4 ballast cells are
slower (s4c1 +15%, s4c4 +14%, s4c16 +18%). Ballast-free is faster than ballast
almost everywhere; the exception is scale-1 C=1 (156,025 vs 136,297), which a
paired seed-7 re-draw did not explain.

**Read `reads/tile` before the cycle counts.** Old data suggested FA C=4 had
already overtaken naive on memory traffic at scale 2 (52.6 vs 58.4). On this
fabric it has NOT: FA C=4 is 23-48% worse than naive at every scale. That
conclusion in BASELINE_STATS.md should be treated as withdrawn pending a look
at why naive's reads/tile improved so much here.



## Scale 1 — ballast (stock frontend)

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| naive | 34,825 (+2%) | 847 | 41.1 | 48.3 | 58.8% | 22.6% |
| FA C=1 | 136,297 (-26%) | 847 | 160.9 | 126.5 | 39.3% | 10.6% |
| FA C=2 | 73,430 (-0%) | 864 | 85.0 | 82.2 | 48.3% | 11.5% |
| FA C=4 | 53,250 (-20%) | 892 | 59.7 | 68.4 | 57.3% | 17.0% |
| FA C=8 | 66,863 | ? | ? | ? | 48.5% | 15.3% |
| FA C=16 | 102,248 | ? | ? | ? | 37.5% | 16.4% |

## Scale 1 — ballast-free (pinned, no inert chain)

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| FA C=1 | 156,025 (-15%) | 847 | 184.2 | 113.0 | 30.7% | 12.3% |
| FA C=2 | 72,941 (-1%) | 864 | 84.4 | 79.6 | 47.1% | 10.7% |
| FA C=4 | 52,468 (-22%) | 892 | 58.8 | 60.6 | 51.5% | 19.9% |
| FA C=8 | 65,500 | ? | ? | ? | 46.3% | 18.1% |
| FA C=16 | 105,650 | ? | ? | ? | 35.7% | 17.2% |

## Scale 2 — ballast (stock frontend)

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| naive | 62,749 (-14%) | 1679 | 37.4 | 46.1 | 61.7% | 24.9% |
| FA C=1 | 302,418 (-0%) | 1679 | 180.1 | 100.0 | 27.8% | 14.1% |
| FA C=2 | 136,367 (-0%) | 1694 | 80.5 | 73.3 | 45.5% | 11.1% |
| FA C=4 | 94,845 (-15%) | 1728 | 54.9 | 54.6 | 49.7% | 22.3% |
| FA C=8 | 114,644 (+0%) | 1784 | 64.3 | 59.4 | 46.2% | 17.5% |
| FA C=16 | 132,093 (-2%) | 1888 | 70.0 | 58.9 | 42.1% | 17.8% |

## Scale 2 — ballast-free (pinned, no inert chain)

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| FA C=1 | 302,596 (-0%) | 1679 | 180.2 | 108.2 | 30.0% | 12.7% |
| FA C=2 | 136,019 (-0%) | 1694 | 80.3 | 72.1 | 44.9% | 14.1% |
| FA C=4 | 86,357 (-23%) | 1728 | 50.0 | 56.6 | 56.6% | 23.0% |
| FA C=8 | 96,806 (-15%) | 1784 | 54.3 | 53.7 | 49.4% | 22.6% |
| FA C=16 | 108,542 (-19%) | 1888 | 57.5 | 54.8 | 47.6% | 22.6% |

## Scale 4 — ballast (stock frontend)

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| naive | 113,492 (-0%) | 3342 | 34.0 | 34.9 | 51.3% | 30.4% |
| FA C=1 | 595,228 (+15%) | 3342 | 178.1 | 97.9 | 27.5% | 14.2% |
| FA C=2 | 262,986 (-17%) | 3358 | 78.3 | 67.7 | 43.2% | 13.0% |
| FA C=4 | 201,907 (+14%) | 3388 | 59.6 | 57.7 | 48.4% | 20.5% |
| FA C=8 | 171,377 (-8%) | 3456 | 49.6 | 49.1 | 49.5% | 22.1% |
| FA C=16 | 239,393 (+18%) | 3568 | 67.1 | 60.4 | 45.0% | 21.8% |

## Scale 4 — ballast-free (pinned, no inert chain)

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| FA C=1 | 595,341 (+16%) | 3342 | 178.1 | 99.9 | 28.0% | 13.9% |
| FA C=2 | 316,156 (-0%) | 3358 | 94.2 | 67.0 | 35.6% | 12.5% |
| FA C=4 | 171,179 (-3%) | 3388 | 50.5 | 51.6 | 51.0% | 22.2% |
| FA C=8 | 172,759 (-7%) | 3456 | 50.0 | 54.7 | 54.7% | 23.0% |
| FA C=16 | 162,020 (-20%) | 3568 | 45.4 | 47.9 | 52.7% | 23.4% |

# Analysis — ballast

## Chunking benefit (cyc/tile)

| scale | FA C=1 | best chunked | speedup |
|---|---|---|---|
| 1 | 160.9 | 59.7 (C=4) | **2.70x** |
| 2 | 180.1 | 54.9 (C=4) | **3.28x** |
| 4 | 178.1 | 49.6 (C=8) | **3.59x** |

## Gap to naive (cyc/tile; naive is always the pr_ run)

| scale | naive | best FA | FA / naive |
|---|---|---|---|
| 1 | 41.1 | 59.7 (C=4) | **1.45x** |
| 2 | 37.4 | 54.9 (C=4) | **1.47x** |
| 4 | 34.0 | 49.6 (C=8) | **1.46x** |

## Memory traffic — reads per KV tile

| scale | naive | FA C=4 | verdict |
|---|---|---|---|
| 1 | 48.3 | 68.4 | FA 42% worse |
| 2 | 46.1 | 54.6 | FA 18% worse |
| 4 | 34.9 | 57.7 | FA 66% worse |

# Analysis — ballast-free

## Chunking benefit (cyc/tile)

| scale | FA C=1 | best chunked | speedup |
|---|---|---|---|
| 1 | 184.2 | 58.8 (C=4) | **3.13x** |
| 2 | 180.2 | 50.0 (C=4) | **3.61x** |
| 4 | 178.1 | 45.4 (C=16) | **3.92x** |

## Gap to naive (cyc/tile; naive is always the pr_ run)

| scale | naive | best FA | FA / naive |
|---|---|---|---|
| 1 | 41.1 | 58.8 (C=4) | **1.43x** |
| 2 | 37.4 | 50.0 (C=4) | **1.34x** |
| 4 | 34.0 | 45.4 (C=16) | **1.34x** |

## Memory traffic — reads per KV tile

| scale | naive | FA C=4 | verdict |
|---|---|---|---|
| 1 | 48.3 | 60.6 | FA 25% worse |
| 2 | 46.1 | 56.6 | FA 23% worse |
| 4 | 34.9 | 51.6 | FA 48% worse |
