#!/usr/bin/env python3
"""Pick the design a run executes on, and materialise it on disk.

Shared by the DAM backend and `run_flow`, so the placer and the compiled node
models can never disagree about which fabric a run targets.
"""
from __future__ import annotations

from pathlib import Path

import generate
from design import Design

HERE = Path(__file__).resolve().parent
CACHE = HERE / '.generated'


def by_name(name: str) -> tuple[Design, Path]:
    path = Path(name)
    for candidate in (path, HERE / name, HERE / f'{name}.json'):
        if candidate.is_file():
            return Design.load(candidate), candidate
    raise ValueError(f'no design {name!r} under {HERE}')


def resolve(*, grid_n: int, grid_x: int, grid_y: int, chiplet: bool = False,
            name: str | None = None, hierarchical: bool | None = None,
            dam_grid: tuple[int, int] = (1, 1)) -> tuple[Design, Path]:
    """The design for this fabric request, plus the file it lives in.

    A checked-in file wins when one matches, so runs stay traceable to a
    reviewed fabric. Anything else is generated into an ignored cache; the
    design's fingerprint reaches the model cache key through the node classes
    it contains, so a generated design can never reuse a stale model.
    """
    if name:
        return by_name(name)
    wanted = generate.build('chiplet' if chiplet else 'non-chiplet', grid_n, grid_x, grid_y,
                            hierarchical=hierarchical, dam_grid=dam_grid)
    for candidate in sorted(HERE.glob('*.json')):
        existing = Design.load(candidate)
        if existing.fingerprint() == wanted.fingerprint():
            return existing, candidate
    CACHE.mkdir(parents=True, exist_ok=True)
    path = CACHE / f'{wanted.name}-{wanted.fingerprint()[:12]}.json'
    if not path.is_file():
        path.write_text(wanted.to_json())
    return wanted, path
