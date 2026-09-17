"""Functional shuffle oracle, independent of PMU storage and cycle timing.

One mask selects destinations for a segment ending at st >= rank - 1.
An input stop >= rank closes a region. Zero masks drop items; entirely empty regions are rejected.
"""
from dataclasses import dataclass
from typing import Iterable


BUCKET_COUNT = 128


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
                     logical_rank: int, inner_rank: int = 2):
    """Shuffle lowered tiles, tracking logical-tile starts independently of t_st.

    The current downtiler appends two physical dimensions. Readers repeat the
    logical stop across all their pieces, including pieces before st reaches
    inner_rank. Output promotion must therefore cover the whole final tile.
    """
    if logical_rank < 1 or inner_rank < 0:
        raise ValueError("logical rank must be positive and inner rank nonnegative")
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
    for logical in shuffle(logical_tiles, masks, logical_rank):
        for index, piece in enumerate(logical.payload):
            last = index == len(logical.payload) - 1
            result.append(PhysicalTile(piece.payload,
                                       logical.st + inner_rank if last else piece.st,
                                       logical.st))
    return result


def shuffle(tiles: Iterable[Tile], masks: Iterable[int], rank: int):
    """Return output tiles; reject incomplete or misaligned inputs."""
    if rank < 1:
        raise ValueError("rank must be positive")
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
            if not isinstance(current_mask, int) or not 0 <= current_mask < (1 << BUCKET_COUNT):
                raise ValueError("mask must be an unsigned 128-bit integer")
        region_open = True
        stored = Tile(tile.payload, min(tile.st, rank - 1))
        for bucket in range(BUCKET_COUNT):
            if current_mask & (1 << bucket):
                buckets[bucket].append(stored)
        if tile.st >= rank:
            nonempty = [bucket for bucket in buckets if bucket]
            if not nonempty:
                raise ValueError("entirely empty shuffle groups are unsupported")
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
