#!/usr/bin/env python3
"""
Pre-compilation validator for BSV compiled programs.

Checks:
  1a) Placement type: config is placed on correct tile type for its group tag
  1b) Placement conflict: no two configs at the same (x,y) without distinct order_index
  2)  Port matching: for every external target, targets[i].pid must equal i

Self-gates: silently exits 0 if the file does not contain writeInstruction.
"""

import re
import sys
import os
from collections import defaultdict

GRID_N = 2

# Multi-chip arrangement (mirrors Parameters.bsv). The fabric is a CHIPS_X x CHIPS_Y
# grid of GRID_N tiles laid into one absolute coordinate space; each chip is offset by
# (cx * per-chip-width, cy * per-chip-height).
CHIPS_X = 2
CHIPS_Y = 1

# ---------------------------------------------------------------------------
# Fabric model  (mirrors ModernHeteroSystemImports.bsv for GRID_N)
# ---------------------------------------------------------------------------

def per_chip_width(n):
    return 2 * n + 1


def per_chip_height(n):
    return 2 * n + 2


def expand_multichip(base_coords, n):
    """Replicate per-chip local coords across the CHIPS_X x CHIPS_Y chip grid."""
    w = per_chip_width(n)
    h = per_chip_height(n)
    out = set()
    for (x, y) in base_coords:
        for cx in range(CHIPS_X):
            for cy in range(CHIPS_Y):
                out.add((x + cx * w, y + cy * h))
    return out

def gen_io_coords(n):
    coords = set()
    for i in range(n):
        coords.add((2 * i + 1, 0))            # top row
    for i in range(n):
        coords.add((0, 2 * i + 1))            # left column
    for i in range(n):
        coords.add((2 * i + 1, 2 * n + 1))   # bottom row
    return coords


def gen_mmu_coords(n):
    coords = set()
    for row in range(n):
        for col in range(n):
            coords.add((2 * col + 1, 2 * row + 1))
    return coords


def gen_pmu_coords(n):
    coords = set()
    num_pmu = n * (2 * n + 1)
    for i in range(num_pmu):
        r = i % n
        q = i // n
        if q % 2 == 0:
            x = 2 * r + 2
        else:
            x = 2 * r + 1
        y = q + 1
        coords.add((x, y))
    return coords


def gen_cu_coords(n):
    coords = set()
    for row in range(n):
        for col in range(n):
            coords.add((2 * col + 2, 2 * row + 2))
    return coords


TAG_TO_TILE = {
    "IO_3META":            "IO",
    "PMU_3META_COMPUTE":   "PMU",
    "MATMUL_0PRE_0POST":   "MMU",
    "COMPUTE_DIRECT":      "CU",
    "META_CHAIN_3":        "MU",
}

CT_MAP = {
    "ComputeType_IO":  "IO",
    "ComputeType_PMU": "PMU",
    "ComputeType_MMU": "MMU",
    "ComputeType_CU":  "CU",
    "ComputeType_MU":  "MU",
}

# ---------------------------------------------------------------------------
# Parser
# ---------------------------------------------------------------------------

_CONFIG_RE = re.compile(
    r"Reconfigurable(\w+)_Config\s+(config_\d+)\s*="
    r"\s*Reconfigurable\1_Config\s*\{([^;]*)\};",
    re.DOTALL,
)

_SID_RE = re.compile(
    r"id:\s*StreamID\{\s*id:\s*(\d+)\s*,\s*compute_type:\s*(ComputeType_\w+)"
)

_PLACE_RE = re.compile(
    r"placement:\s*tagged\s+Valid\s+Location\{\s*"
    r"x:\s*fromInteger\((\d+)\)\s*,\s*y:\s*fromInteger\((\d+)\)"
)

_ORDER_RE = re.compile(r"order_index:\s*(\d+)")

_GPID_RE = re.compile(
    r"GlobalPortID\{\s*sid:\s*StreamID\{\s*id:\s*(\d+)\s*,"
    r"\s*compute_type:\s*(ComputeType_\w+)\s*\}\s*,\s*pid:\s*(\d+)\s*\}"
)

_PARALLEL_RE = re.compile(
    r"parallel:\s*tagged\s+Valid\s+ParallelConfig\s*\{\s*"
    r"n:\s*(\d+)\s*,\s*m:\s*(\d+)\s*,\s*mode:\s*(\w+)\s*\}"
)
_ACCUM_RANK_RE = re.compile(r"accum_rank:\s*tagged\s+Valid\s+(\d+)")
_BUFFERIZE_RANK_RE = re.compile(r"BufferizeConfig\s*\{[^}]*rank:\s*(\d+)")
_REPEAT_CFG_RE = re.compile(
    r"repeat_cfg:\s*RepeatConfig\s*\{\s*"
    r"count:\s*(\d+)\s*,\s*rank:\s*(\d+)\s*,\s*promotes:\s*(\w+)\s*\}"
)


def parse_bufferize_configs(body):
    """Extract BufferizeConfig details from a config body string."""
    results = []
    for m in re.finditer(r"Tag_Bufferize\s+BufferizeConfig\s*\{(.+?)\}\s*\)", body):
        full_text = m.group(0)
        buf_body = m.group(1)
        cfg = {}

        rank_m = re.search(r"(?<!\w)rank:\s*(\d+)", buf_body)
        cfg["rank"] = int(rank_m.group(1)) if rank_m else None

        par_m = _PARALLEL_RE.search(full_text)
        if par_m:
            cfg["parallel_n"] = int(par_m.group(1))
            cfg["parallel_m"] = int(par_m.group(2))
            cfg["parallel_mode"] = par_m.group(3)
        else:
            cfg["parallel_n"] = None
            cfg["parallel_m"] = None
            cfg["parallel_mode"] = None

        accum_m = _ACCUM_RANK_RE.search(buf_body)
        cfg["accum_rank"] = int(accum_m.group(1)) if accum_m else None

        rep_m = _REPEAT_CFG_RE.search(full_text)
        cfg["repeat_count"] = int(rep_m.group(1)) if rep_m else 0
        cfg["repeat_rank"] = int(rep_m.group(2)) if rep_m else 0

        results.append(cfg)
    return results


def parse_targets(body):
    m = re.search(r"^\s*targets:\s*(.+)$", body, re.MULTILINE)
    if not m:
        return []
    targets_text = m.group(1)
    results = []
    for gp in _GPID_RE.finditer(targets_text):
        prefix = targets_text[: gp.start()]
        port_idx = prefix.count("Cons(") - 1
        results.append(
            {
                "port_idx": port_idx,
                "target_sid": int(gp.group(1)),
                "target_type": CT_MAP.get(gp.group(2), gp.group(2)),
                "pid": int(gp.group(3)),
            }
        )
    return results


def parse_configs(text):
    configs = []
    for m in _CONFIG_RE.finditer(text):
        tag_name = m.group(1)
        config_name = m.group(2)
        body = m.group(3)
        line_no = text[: m.start()].count("\n") + 1

        cfg = {
            "name": config_name,
            "tag": tag_name,
            "tile_type": TAG_TO_TILE.get(tag_name, "UNKNOWN"),
            "line": line_no,
        }

        sid_m = _SID_RE.search(body)
        if sid_m:
            cfg["stream_id"] = int(sid_m.group(1))
            cfg["compute_type"] = CT_MAP.get(sid_m.group(2), sid_m.group(2))
        else:
            cfg["stream_id"] = -1
            cfg["compute_type"] = "UNKNOWN"

        place_m = _PLACE_RE.search(body)
        cfg["placement"] = (
            (int(place_m.group(1)), int(place_m.group(2))) if place_m else None
        )

        order_m = _ORDER_RE.search(body)
        cfg["order_index"] = int(order_m.group(1)) if order_m else 0

        cfg["targets"] = parse_targets(body)
        cfg["bufferize_configs"] = parse_bufferize_configs(body)
        configs.append(cfg)
    return configs


# ---------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------

def check_placements(configs, n):
    errors = []
    valid = {
        "IO":  expand_multichip(gen_io_coords(n), n),
        "PMU": expand_multichip(gen_pmu_coords(n), n),
        "MMU": expand_multichip(gen_mmu_coords(n), n),
        "CU":  expand_multichip(gen_cu_coords(n), n),
    }
    coord_types = {}
    for tile_type, coords in valid.items():
        for c in coords:
            coord_types.setdefault(c, []).append(tile_type)

    for cfg in configs:
        xy = cfg["placement"]
        if xy is None:
            continue
        expected = cfg["tile_type"]
        if expected == "MU":
            errors.append(
                f"ERROR [placement] line {cfg['line']}: {cfg['name']} "
                f"({cfg['compute_type']} stream {cfg['stream_id']}) is a META_CHAIN "
                f"group but no MU tiles exist in the fabric"
            )
            continue
        if xy not in valid.get(expected, set()):
            actual = coord_types.get(xy, ["nothing"])
            errors.append(
                f"ERROR [placement] line {cfg['line']}: {cfg['name']} "
                f"({cfg['compute_type']} stream {cfg['stream_id']}) placed at "
                f"({xy[0]}, {xy[1]}) but that is a {'/'.join(actual)} tile, "
                f"not a {expected} tile"
            )

    groups = defaultdict(list)
    for cfg in configs:
        if cfg["placement"] is not None:
            groups[cfg["placement"]].append(cfg)
    for xy, cfgs in groups.items():
        if len(cfgs) <= 1:
            continue
        orders = [c["order_index"] for c in cfgs]
        names = [c["name"] for c in cfgs]
        # Scheduler convention: order_index 0 is the first/unordered phase
        # (always eligible); later phases use 1, 2, ... gated by
        # resource_order_level. Sharing a tile therefore requires DISTINCT
        # order indices, with 0 allowed for exactly one config.
        if len(orders) != len(set(orders)):
            errors.append(
                f"ERROR [placement] line {cfgs[0]['line']}: multiple configs at "
                f"({xy[0]}, {xy[1]}): {', '.join(names)} have duplicate "
                f"order_index values {orders}"
            )
    return errors


def check_parallel_configs(configs):
    errors = []
    for cfg in configs:
        for buf in cfg.get("bufferize_configs", []):
            n = buf.get("parallel_n")
            m = buf.get("parallel_m")
            if n is None:
                continue

            label = f"line {cfg['line']}: {cfg['name']}"

            if n < 1 or n > 8:
                errors.append(
                    f"ERROR [parallel] {label}: parallel_n={n} must be 1..8"
                )
            if m < 1 or m > 8:
                errors.append(
                    f"ERROR [parallel] {label}: parallel_m={m} must be 1..8"
                )
            if (n > 1 or m > 1) and buf.get("accum_rank") is not None:
                errors.append(
                    f"ERROR [parallel] {label}: parallel mode (n={n}, m={m}) "
                    f"is mutually exclusive with accum_rank"
                )
    return errors


def check_ports(configs):
    errors = []
    for cfg in configs:
        self_sid = (cfg["stream_id"], cfg["compute_type"])
        for t in cfg["targets"]:
            target_sid = (t["target_sid"], t["target_type"])
            if target_sid == self_sid:
                continue
            if t["pid"] != t["port_idx"]:
                errors.append(
                    f"ERROR [port] line {cfg['line']}: {cfg['name']} "
                    f"targets[{t['port_idx']}] -> {t['target_type']}:{t['target_sid']} "
                    f"with pid={t['pid']}, but must be pid={t['port_idx']} "
                    f"(output port index must match input port)"
                )
    return errors


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main():
    if len(sys.argv) < 2:
        print("Usage: validate_program.py <bsv_file>", file=sys.stderr)
        sys.exit(1)

    filepath = sys.argv[1]
    if not os.path.exists(filepath):
        print(f"File not found: {filepath}", file=sys.stderr)
        sys.exit(1)

    with open(filepath, "r") as f:
        text = f.read()

    if "writeInstruction" not in text:
        sys.exit(0)

    configs = parse_configs(text)
    if not configs:
        print(
            f"WARNING: {filepath} has writeInstruction but no configs parsed",
            file=sys.stderr,
        )
        sys.exit(0)

    errors = (
        check_placements(configs, GRID_N)
        + check_ports(configs)
        + check_parallel_configs(configs)
    )

    if errors:
        print(f"\n=== Program validation FAILED for {filepath} ===\n")
        for e in errors:
            print(f"  {e}")
        print(f"\n  {len(errors)} error(s) found. Fix these before compiling.\n")
        sys.exit(1)
    else:
        print(
            f"=== Program validation PASSED for {filepath} "
            f"({len(configs)} configs checked) ==="
        )
        sys.exit(0)


if __name__ == "__main__":
    main()
