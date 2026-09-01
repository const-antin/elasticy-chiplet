# Sweep results — joint fabric (823e55a6, 08-31 16:11)

_Updated 01:49 · `python3 scripts/flash_decode_drivers/live_table.py`_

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
| 8 | 2 | 114,122 | 113,309 (DEADLOCK) | 8,807 (DEADLOCK) |
| 16 | 2 | 134,512 | 106,913 (DEADLOCK) | 101,444 (DEADLOCK) |
| 1 | 4 | 515,434 | ~274,106 (running) | ~27,715 (running) |
| 2 | 4 | 316,748 | 139,342 (DEADLOCK) | 138,980 (DEADLOCK) |
| 4 | 4 | 176,635 | ~180,509 (running) | ~24,288 (running) |
| 8 | 4 | 185,878 | 171,377 (-8%) | ~19,176 (running) |
| 16 | 4 | 202,997 | ~170,169 (running) | ~20,953 (running) |

## naive

| S | old baseline | joint fabric |
|---|---|---|
| 1 | 34,010 | 34,825 (+2%) |
| 2 | 72,827 | 62,749 (-14%) |
| 4 | 113,624 | 113,492 (-0%) |

_17 of 30 FA cells complete._

---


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
| FA C=8 | – | – | – | – | – | – |
| FA C=16 | – | – | – | – | – | – |

## Scale 2 — ballast-free (pinned, no inert chain)

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| FA C=1 | 302,596 (-0%) | 1679 | 180.2 | 108.2 | 30.0% | 12.7% |
| FA C=2 | 136,019 (-0%) | 1694 | 80.3 | 72.1 | 44.9% | 14.1% |
| FA C=4 | 86,357 (-23%) | 1728 | 50.0 | 56.6 | 56.6% | 23.0% |
| FA C=8 | – | – | – | – | – | – |
| FA C=16 | – | – | – | – | – | – |

## Scale 4 — ballast (stock frontend)

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| naive | 113,492 (-0%) | 3342 | 34.0 | 34.9 | 51.3% | 30.4% |
| FA C=1 | – | – | – | – | – | – |
| FA C=2 | – | – | – | – | – | – |
| FA C=4 | – | – | – | – | – | – |
| FA C=8 | 171,377 (-8%) | 3456 | 49.6 | 49.1 | 49.5% | 22.1% |
| FA C=16 | – | – | – | – | – | – |

## Scale 4 — ballast-free (pinned, no inert chain)

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| FA C=1 | – | – | – | – | – | – |
| FA C=2 | – | – | – | – | – | – |
| FA C=4 | – | – | – | – | – | – |
| FA C=8 | – | – | – | – | – | – |
| FA C=16 | – | – | – | – | – | – |

# Analysis — ballast

## Chunking benefit (cyc/tile)

| scale | FA C=1 | best chunked | speedup |
|---|---|---|---|
| 1 | 160.9 | 59.7 (C=4) | **2.70x** |
| 2 | 180.1 | 54.9 (C=4) | **3.28x** |
| 4 | – | 49.6 (C=8) | – |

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
| 4 | 34.9 | – | – |

# Analysis — ballast-free

## Chunking benefit (cyc/tile)

| scale | FA C=1 | best chunked | speedup |
|---|---|---|---|
| 1 | 184.2 | 58.8 (C=4) | **3.13x** |
| 2 | 180.2 | 50.0 (C=4) | **3.61x** |
| 4 | – | – | – |

## Gap to naive (cyc/tile; naive is always the pr_ run)

| scale | naive | best FA | FA / naive |
|---|---|---|---|
| 1 | 41.1 | 58.8 (C=4) | **1.43x** |
| 2 | 37.4 | 50.0 (C=4) | **1.34x** |
| 4 | 34.0 | – | – |

## Memory traffic — reads per KV tile

| scale | naive | FA C=4 | verdict |
|---|---|---|---|
| 1 | 48.3 | 60.6 | FA 25% worse |
| 2 | 46.1 | 56.6 | FA 23% worse |
| 4 | 34.9 | – | – |
