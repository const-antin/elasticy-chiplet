"""Functional shuffle oracle, independent of PMU storage and cycle timing.

One mask selects destinations for a segment ending at st >= rank - 1.
An input stop >= rank closes a region. Input masks must be nonzero, so every
region has data on which to carry its output boundary.

Masks are global expert masks. A shuffle owns global indices
[offset, offset + BUCKET_COUNT); local bucket b is global expert offset + b.
Indices outside that window belong to a different shuffle over the same global
mask stream and are ignored here, exactly as the hardware shift/truncate does.
"""
from dataclasses import dataclass
from typing import Iterable


BUCKET_COUNT = 128
# One index tile carries the global mask, so the offset window must fit inside
# it. 1024 bits is the tile width at the default four-bit scalar.
MASK_BITS = 1024


def local_mask(mask, offset):
    """Translate a global expert mask into this shuffle's local bucket mask."""
    if not isinstance(mask, int) or isinstance(mask, bool) or mask <= 0:
        raise ValueError("mask must be a nonzero unsigned global expert mask")
    if mask >= 1 << MASK_BITS:
        raise ValueError("mask does not fit in one index tile")
    local = (mask >> offset) & ((1 << BUCKET_COUNT) - 1)
    if local == 0:
        raise ValueError("mask selects no bucket inside this shuffle's offset window")
    return local


@dataclass(frozen=True)
class Tile:
    payload: object
    st: int


@dataclass(frozen=True)
class PhysicalTile:
    payload: object
    st: int
    t_st: int


def shuffle_physical(tiles: Iterable[PhysicalTile], masks: Iterable[int],
                     logical_rank: int, inner_rank: int = 2, offset: int = 0):
    """Shuffle lowered tiles, tracking logical-tile starts independently of t_st.

    The current downtiler appends two physical dimensions. Readers repeat the
    logical stop across all their pieces, including pieces before st reaches
    inner_rank. Output promotion must therefore cover the whole final tile.
    """
    if logical_rank < 1 or inner_rank < 1:
        raise ValueError("ranks must be positive")
    logical_tiles = []
    pieces = []
    for tile in tiles:
        if tile.st < 0 or tile.t_st < 0:
            raise ValueError("stop levels must be nonnegative")
        if pieces and tile.t_st != pieces[0].t_st:
            raise ValueError("logical stop changed within a logical tile")
        pieces.append(tile)
        if tile.st >= inner_rank:
            if tile.st - inner_rank != tile.t_st:
                raise ValueError("physical/logical boundary mismatch")
            logical_tiles.append(Tile(tuple(pieces), tile.t_st))
            pieces = []
    if pieces:
        raise ValueError("incomplete logical tile")
    result = []
    for logical in shuffle(logical_tiles, masks, logical_rank, offset):
        for index, piece in enumerate(logical.payload):
            last = index == len(logical.payload) - 1
            result.append(PhysicalTile(piece.payload,
                                       logical.st + inner_rank if last else piece.st,
                                       logical.st))
    return result


def shuffle(tiles: Iterable[Tile], masks: Iterable[int], rank: int, offset: int = 0):
    """Return output tiles; reject incomplete or misaligned inputs."""
    if rank < 1:
        raise ValueError("rank must be positive")
    if not 0 <= offset < MASK_BITS:
        raise ValueError("offset must address a bucket window inside one index tile")
    indices = iter(masks)
    buckets = [[] for _ in range(BUCKET_COUNT)]
    current_mask = None
    region_open = False
    output = []
    for tile in tiles:
        if tile.st < 0:
            raise ValueError("stop levels must be nonnegative")
        if current_mask is None:
            try:
                current_mask = next(indices)
            except StopIteration as exc:
                raise ValueError("missing segment mask") from exc
            current_mask = local_mask(current_mask, offset)
        region_open = True
        stored = Tile(tile.payload, min(tile.st, rank - 1))
        for bucket in range(BUCKET_COUNT):
            if current_mask & (1 << bucket):
                buckets[bucket].append(stored)
        if tile.st >= rank:
            nonempty = [bucket for bucket in buckets if bucket]
            for position, bucket in enumerate(nonempty):
                output.extend(bucket[:-1])
                final_st = tile.st + 1 if position == len(nonempty) - 1 else bucket[-1].st + 1
                output.append(Tile(bucket[-1].payload, final_st))
            buckets = [[] for _ in range(BUCKET_COUNT)]
            region_open = False
        if tile.st >= rank - 1:
            current_mask = None
    if region_open:
        raise ValueError("input ended before its region boundary")
    sentinel = object()
    if next(indices, sentinel) is not sentinel:
        raise ValueError("unused segment masks")
    return output
