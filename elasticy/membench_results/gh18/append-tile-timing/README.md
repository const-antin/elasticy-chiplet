# Tile side changes append control timing

A focused production RowWiseAppend simulation holds the logical index (8),
four tensor tile messages, stop markers, and vector availability (cycle20)
constant. Only TILE_SIZE_C changes; scalar width stays4. No arithmetic workload
is used. Both runs validate four output messages, stop levels, and End.

| Tile side | Output cycles | End cycle |
|---:|---|---:|
| 4 | 2,3,20,21 | 22 |
| 16 | 20,21,22,23 | 24 |

RowWiseAppend selects the tile containing the logical row using TILE_SIZE.
With side4, it forwards two tiles before waiting for the vector; with side16,
it waits on the first tile. Thus tile side can change backpressure and timing
without arithmetic. This is not an explanation or estimate of the full layer's
3752-cycle gap. It also is not a matched reproduction of the archived parameter
set (whose scalar width differed). The pinned layer contains RowWiseAppend and
ColWiseAppend, making this a relevant mechanism to investigate.

AppendTiming.bsv retains the exact fixture; commands, compressed build/run logs,
source difference checks, and hashes are retained alongside it. Original isolated
workspaces and runner are in build/gh18-append-tile-timing/. No production source
or running benchmark variant was changed.
