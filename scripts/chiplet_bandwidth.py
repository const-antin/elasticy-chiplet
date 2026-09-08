"""Encode runtime bandwidth for ChipletSystem; never invokes a compiler.

Words are ordered by row-major chip, side N/E/S/W, ingress/egress, then
credits/period/bypass. A credit pays for one physical data-channel transfer.
"""
import argparse
from pathlib import Path

SIDES = ("north", "east", "south", "west")
DIRECTIONS = ("ingress", "egress")


def _uint32(value, name, *, positive=False):
    if type(value) is not int or not int(positive) <= value < 2**32:
        raise ValueError(f"{name} must be a {'positive ' if positive else ''}uint32")


def encode_bandwidth(grid_x, grid_y, *, credits, period, bypass=False, overrides=None):
    """Return complete hex; overrides map (x,y,side,direction) to (C,P,bypass)."""
    _uint32(grid_x, "grid_x", positive=True)
    _uint32(grid_y, "grid_y", positive=True)
    if grid_x * grid_y * 24 > 65536:
        raise ValueError("chiplet bandwidth table exceeds 16-bit hardware address space")
    _uint32(credits, "credits")
    _uint32(period, "period", positive=True)
    if type(bypass) is not bool:
        raise ValueError("bypass must be bool")
    overrides = {} if overrides is None else overrides
    for key, setting in overrides.items():
        x, y, side, direction = key
        if type(x) is not int or type(y) is not int or not (0 <= x < grid_x and 0 <= y < grid_y):
            raise ValueError(f"override chip outside grid: {key}")
        if side not in SIDES or direction not in DIRECTIONS:
            raise ValueError(f"invalid override side/direction: {key}")
        c, p, b = setting
        _uint32(c, "override credits")
        _uint32(p, "override period", positive=True)
        if type(b) is not bool:
            raise ValueError("override bypass must be bool")
    words = []
    for y in range(grid_y):
        for x in range(grid_x):
            for side in SIDES:
                for direction in DIRECTIONS:
                    c, p, b = overrides.get((x, y, side, direction), (credits, period, bypass))
                    words.extend((c, p, int(b)))
    return "".join(f"{word:08x}\n" for word in words)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--grid-x", type=int, default=2)
    parser.add_argument("--grid-y", type=int, default=2)
    parser.add_argument("--credits", type=int, default=1)
    parser.add_argument("--period", type=int, default=1)
    parser.add_argument("--bypass", action="store_true")
    parser.add_argument("--output", type=Path, default=Path("chiplet_bandwidth.hex"))
    parser.add_argument("--override", action="append", default=[],
                        metavar="X,Y,SIDE,DIRECTION,CREDITS,PERIOD,BYPASS")
    args = parser.parse_args()
    try:
        overrides = {}
        for item in args.override:
            x, y, side, direction, c, p, b = item.split(",")
            if b not in ("0", "1"):
                raise ValueError("override BYPASS must be 0 or 1")
            key = (int(x), int(y), side, direction)
            if key in overrides:
                raise ValueError(f"duplicate override: {key}")
            overrides[key] = (int(c), int(p), b == "1")
        content = encode_bandwidth(args.grid_x, args.grid_y, credits=args.credits,
            period=args.period, bypass=args.bypass, overrides=overrides)
    except ValueError as exc:
        parser.error(str(exc))
    args.output.write_text(content)
    print(f"Wrote {args.output}: {args.grid_x}x{args.grid_y} chiplets, eight budgets each")


if __name__ == "__main__":
    main()
