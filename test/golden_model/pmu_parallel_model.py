"""
Golden model for the PMU parallel store/read feature.

Simulates the PMU's behavior for:
  - Standard (non-parallel) store/read
  - Linear-to-blocked parallel read
  - Blocked-to-linear parallel read
  - Repeat at any rank level
  - Promotes on last repeat

Outputs an ordered list of (tile_index, stop_token, end_token) tuples
that match what the hardware PMU should produce.
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from typing import Optional


class ParallelMode(Enum):
    STANDARD = "standard"
    LINEAR_TO_BLOCKED = "linear_to_blocked"
    BLOCKED_TO_LINEAR = "blocked_to_linear"


@dataclass
class PMUConfig:
    rows: int
    cols: int
    store_rank: int = 1
    parallel_mode: ParallelMode = ParallelMode.STANDARD
    n: int = 1  # column parallelization factor
    m: int = 1  # row parallelization factor
    repeat_count: int = 0  # 0 = no repeat, N = emit N times total
    repeat_rank: int = 0  # which output rank triggers repeat
    repeat_promotes: bool = False

    def validate(self):
        assert self.rows > 0 and self.cols > 0
        assert self.n >= 1 and self.n <= 8
        assert self.m >= 1 and self.m <= 8
        assert self.cols % self.n == 0, f"n={self.n} must divide cols={self.cols}"
        assert self.rows % self.m == 0, f"m={self.m} must divide rows={self.rows}"
        rows_per_mgroup = self.rows // self.m
        assert rows_per_mgroup <= 8, f"rows/m={rows_per_mgroup} exceeds 8-entry heads limit"
        if self.parallel_mode != ParallelMode.STANDARD:
            assert self.n > 0 and self.m > 0
        if self.repeat_count > 0:
            assert self.repeat_rank > 0


@dataclass
class OutputTile:
    tile_index: int
    stop_token: int
    end_token: int

    def __repr__(self):
        return f"({self.tile_index}, st={self.stop_token}, et={self.end_token})"


def process_stop_token(st: int, rank: int) -> tuple[int, bool]:
    """Mirror BSV processStopToken: if st >= rank, emit and reduce."""
    if st >= rank:
        return (st - rank, True)
    return (st, False)


def generate_linear_input(rows: int, cols: int) -> list[tuple[int, int]]:
    """
    Generate row-major input stream: tiles with indices 0..rows*cols-1.
    Returns list of (tile_index, stop_token).
    st=1 at end of each row, st=0 otherwise.
    """
    tiles = []
    for r in range(rows):
        for c in range(cols):
            idx = r * cols + c
            last_col = (c == cols - 1)
            last_row = (r == rows - 1)
            if last_col and last_row:
                st = 2
            elif last_col:
                st = 1
            else:
                st = 0
            tiles.append((idx, st))
    return tiles


def generate_blocked_input(rows: int, cols: int, n: int, m: int) -> list[tuple[int, int]]:
    """
    Generate blocked input stream: sub-blocks in m-group order.
    Within each sub-block: rows/m rows of cols/n tiles each.
    Stop tokens: st=1 end of row in sub-block, st=2 end of sub-block,
                 st=3 end of m-group row (last cc), st=4 end of entire tile.
    Tile indices use the logical (row-major) numbering.
    """
    tiles = []
    chunk_rows = rows // m
    chunk_cols = cols // n

    for mg in range(m):
        for cc in range(n):
            for r_off in range(chunk_rows):
                for c_off in range(chunk_cols):
                    row = mg * chunk_rows + r_off
                    col = cc * chunk_cols + c_off
                    idx = row * cols + col

                    is_last_col = (c_off == chunk_cols - 1)
                    is_last_row = (r_off == chunk_rows - 1)
                    is_last_cc = (cc == n - 1)
                    is_last_mg = (mg == m - 1)

                    if is_last_col and is_last_row and is_last_cc and is_last_mg:
                        st = 4
                    elif is_last_col and is_last_row and is_last_cc:
                        st = 3
                    elif is_last_col and is_last_row:
                        st = 2
                    elif is_last_col:
                        st = 1
                    else:
                        st = 0
                    tiles.append((idx, st))
    return tiles


def simulate_store(input_stream: list[tuple[int, int]], rank: int) -> list[tuple[int, int, bool]]:
    """
    Simulate the PMU store path.
    Returns list of (tile_index, stored_st, emit) after processStopToken.
    """
    result = []
    for tile_idx, st in input_stream:
        new_st, emit = process_stop_token(st, rank)
        result.append((tile_idx, new_st, emit))
    return result


def _build_row_heads(stored: list[tuple[int, int, bool]]) -> list[list[int]]:
    """
    Build row heads from stored stream: each emit=True marks the end of a row.
    Returns list of rows, where each row is a list of tile indices.
    """
    rows = []
    current_row = []
    for tile_idx, _st, emit in stored:
        current_row.append(tile_idx)
        if emit:
            rows.append(current_row)
            current_row = []
    if current_row:
        rows.append(current_row)
    return rows


def _build_subblock_streams(stored: list[tuple[int, int, bool]], rank: int) -> list[list[int]]:
    """
    Build sub-block streams from stored data (for blocked-to-linear).
    Each emit at the store rank marks the end of a sub-block.
    Each sub-block has internal row-chunks (emit at rank-1).
    Returns list of sub-blocks, each being a flat list of tile indices.
    """
    subblocks = []
    current = []
    for tile_idx, stored_st, emit in stored:
        current.append(tile_idx)
        if emit:
            subblocks.append(current)
            current = []
    if current:
        subblocks.append(current)
    return subblocks


def read_standard(cfg: PMUConfig, stored: list[tuple[int, int, bool]]) -> list[OutputTile]:
    """Standard read: output tiles in stored order, re-add rank on last tile of each sub-stream."""
    output = []
    for tile_idx, stored_st, emit in stored:
        out_st = stored_st + cfg.store_rank if emit else stored_st
        et = 0
        output.append(OutputTile(tile_idx, out_st, et))
    return output


def read_linear_to_blocked(cfg: PMUConfig, stored: list[tuple[int, int, bool]]) -> list[OutputTile]:
    """
    Read stored linear data in blocked order.
    Input was row-major; output should be sub-blocks.
    """
    rows_data = _build_row_heads(stored)
    total_rows = len(rows_data)
    assert total_rows == cfg.rows, f"Expected {cfg.rows} rows, got {total_rows}"

    chunk_cols = cfg.cols // cfg.n
    chunk_rows = cfg.rows // cfg.m

    output = []

    for mg in range(cfg.m):
        row_cursors = [0] * chunk_rows

        for cc in range(cfg.n):
            for r_off in range(chunk_rows):
                abs_row = mg * chunk_rows + r_off
                row_tiles = rows_data[abs_row]
                cursor = row_cursors[r_off]

                for c_off in range(chunk_cols):
                    tile_idx = row_tiles[cursor + c_off]

                    is_last_col = (c_off == chunk_cols - 1)
                    is_last_row = (r_off == chunk_rows - 1)
                    is_last_cc = (cc == cfg.n - 1)
                    is_last_mg = (mg == cfg.m - 1)

                    if is_last_col and is_last_row and is_last_cc and is_last_mg:
                        st = 4
                    elif is_last_col and is_last_row and is_last_cc:
                        st = 3
                    elif is_last_col and is_last_row:
                        st = 2
                    elif is_last_col:
                        st = 1
                    else:
                        st = 0

                    output.append(OutputTile(tile_idx, st, 0))

                row_cursors[r_off] = cursor + chunk_cols

    return output


def read_blocked_to_linear(cfg: PMUConfig, stored: list[tuple[int, int, bool]]) -> list[OutputTile]:
    """
    Read stored blocked data in linear (row-major) order.
    Input was sub-blocks; output should be full rows.
    """
    chunk_cols = cfg.cols // cfg.n
    chunk_rows = cfg.rows // cfg.m

    subblocks = _build_subblock_streams(stored, cfg.store_rank)
    assert len(subblocks) == cfg.n * cfg.m, \
        f"Expected {cfg.n * cfg.m} sub-blocks, got {len(subblocks)}"

    def subblock_idx(mg: int, cc: int) -> int:
        return mg * cfg.n + cc

    sb_cursors = [0] * (cfg.n * cfg.m)

    output = []

    for mg in range(cfg.m):
        for r_off in range(chunk_rows):
            for cc in range(cfg.n):
                sbi = subblock_idx(mg, cc)
                sb = subblocks[sbi]
                cursor = sb_cursors[sbi]

                for c_off in range(chunk_cols):
                    tile_idx = sb[cursor + c_off]
                    is_last_in_row = (cc == cfg.n - 1 and c_off == chunk_cols - 1)
                    is_last_row = (mg == cfg.m - 1 and r_off == chunk_rows - 1)

                    if is_last_in_row and is_last_row:
                        st = 2
                    elif is_last_in_row:
                        st = 1
                    else:
                        st = 0

                    output.append(OutputTile(tile_idx, st, 0))

                sb_cursors[sbi] = cursor + chunk_cols

    return output


def apply_repeat(output: list[OutputTile], cfg: PMUConfig) -> list[OutputTile]:
    """
    Apply repeat logic: sections delimited by a tile whose own stop token
    reaches repeat_rank each independently replay repeat_count times, in
    place, immediately (section0 pass1, section0 pass2, ..., then section1
    pass1, section1 pass2, ... -- not interleaved across sections).

    Promotion/flattening on a section's own terminator (the one tile whose
    stop_token >= repeat_rank -- interior tiles are never touched):
      - On every NON-final pass, the terminator is FLATTENED down to exactly
        repeat_rank, even if its natural (no-repeat) value is higher. This
        represents "this pass hasn't really finished the outer thing yet, so
        don't claim it has" -- the section is about to repeat, so any outer
        boundary this tile would have naturally closed must not be reported
        early.
      - On the FINAL pass, the terminator shows its true natural value + 1
        (not flattened_value + 1) if repeat_promotes -- the +1 represents the
        repeat dimension itself now also closing, layered on top of whatever
        outer levels this tile's natural value already represented.

    This matches elasticy-rust-sim's smu.rs
    (parallel_l2b_repeat_promote_rank3_splits_intramatrix_sections), which is
    itself verified byte-for-byte against hwsim-df's dfsim reference model
    for PMU0's real production config (GitHub issue #3): mg0 (natural=rank)
    goes 3,4; mg1 (natural=rank+1, i.e. it's also the outer matrix boundary)
    goes 3 (flattened from 4), 5 -- NOT 4,5. An earlier version of this
    function that left non-final passes at their unflattened natural value
    reproduced neither this nor the buggy pre-fix BSV output.
    """
    if cfg.repeat_count <= 1:
        return output

    sections = _split_at_rank(output, cfg.repeat_rank)
    result = []

    for section in sections:
        for rep in range(cfg.repeat_count):
            is_last = (rep == cfg.repeat_count - 1)
            for i, tile in enumerate(section):
                st = tile.stop_token
                et = tile.end_token
                is_terminator = (i == len(section) - 1)
                if is_terminator and not is_last:
                    et = 0
                    if cfg.repeat_promotes:
                        st = cfg.repeat_rank
                elif is_terminator and is_last and cfg.repeat_promotes:
                    st += 1
                result.append(OutputTile(tile.tile_index, st, et))

    return result


def _split_at_rank(output: list[OutputTile], rank: int) -> list[list[OutputTile]]:
    """Split output into sections delimited by stop_token >= rank."""
    sections = []
    current = []
    for tile in output:
        current.append(tile)
        if tile.stop_token >= rank:
            sections.append(current)
            current = []
    if current:
        sections.append(current)
    return sections


def simulate_pmu(cfg: PMUConfig) -> list[OutputTile]:
    """
    Full PMU simulation: generate input -> store -> read -> repeat.
    Returns the expected output stream.
    """
    cfg.validate()

    if cfg.parallel_mode == ParallelMode.STANDARD:
        input_stream = generate_linear_input(cfg.rows, cfg.cols)
        stored = simulate_store(input_stream, cfg.store_rank)
        output = read_standard(cfg, stored)
    elif cfg.parallel_mode == ParallelMode.LINEAR_TO_BLOCKED:
        input_stream = generate_linear_input(cfg.rows, cfg.cols)
        stored = simulate_store(input_stream, cfg.store_rank)
        output = read_linear_to_blocked(cfg, stored)
    elif cfg.parallel_mode == ParallelMode.BLOCKED_TO_LINEAR:
        input_stream = generate_blocked_input(cfg.rows, cfg.cols, cfg.n, cfg.m)
        stored = simulate_store(input_stream, 2)
        output = read_blocked_to_linear(cfg, stored)
    else:
        raise ValueError(f"Unknown parallel mode: {cfg.parallel_mode}")

    if cfg.repeat_count > 1:
        output = apply_repeat(output, cfg)

    return output


# ============================================================================
# Self-tests
# ============================================================================

def _assert_tile_sequence(output: list[OutputTile], expected_indices: list[int], label: str):
    actual = [t.tile_index for t in output]
    assert actual == expected_indices, \
        f"{label}: tile index mismatch.\n  expected: {expected_indices}\n  actual:   {actual}"


def _assert_st_at(output: list[OutputTile], pos: int, expected_st: int, label: str):
    actual = output[pos].stop_token
    assert actual == expected_st, \
        f"{label}: st mismatch at pos {pos}. expected={expected_st}, actual={actual}"


def test_standard_identity():
    """Standard mode with n=1, m=1 should be identity."""
    cfg = PMUConfig(rows=4, cols=4, store_rank=1)
    output = simulate_pmu(cfg)
    assert len(output) == 16
    _assert_tile_sequence(output, list(range(16)), "standard_identity")
    for i in range(16):
        expected_st = 2 if i == 15 else (1 if (i + 1) % 4 == 0 else 0)
        _assert_st_at(output, i, expected_st, "standard_identity")
    print("  PASS: test_standard_identity")


def test_linear_to_blocked_4x4_n2_m2():
    """
    4x4 tile, n=2, m=2 -> linear to blocked.
    Rows stored: [0,1,2,3], [4,5,6,7], [8,9,10,11], [12,13,14,15]
    m-group 0 = rows 0,1 (2 rows per m-group)
    n=2 -> chunk_cols = 2

    Sub-blocks (m-group 0):
      cc=0: row0[0:2]=[0,1], row1[0:2]=[4,5]  -> tiles: 0,1,4,5
      cc=1: row0[2:4]=[2,3], row1[2:4]=[6,7]  -> tiles: 2,3,6,7

    Sub-blocks (m-group 1):
      cc=0: row2[0:2]=[8,9], row3[0:2]=[12,13]  -> tiles: 8,9,12,13
      cc=1: row2[2:4]=[10,11], row3[2:4]=[14,15] -> tiles: 10,11,14,15
    """
    cfg = PMUConfig(
        rows=4, cols=4, store_rank=1,
        parallel_mode=ParallelMode.LINEAR_TO_BLOCKED,
        n=2, m=2
    )
    output = simulate_pmu(cfg)
    assert len(output) == 16

    expected_indices = [
        0, 1, 4, 5,      # sub-block(mg=0, cc=0)
        2, 3, 6, 7,      # sub-block(mg=0, cc=1)
        8, 9, 12, 13,    # sub-block(mg=1, cc=0)
        10, 11, 14, 15,  # sub-block(mg=1, cc=1)
    ]
    _assert_tile_sequence(output, expected_indices, "l2b_4x4_n2m2")

    # st=1 end of row-chunk, st=2 end of sub-block,
    # st=3 end of m-group row (last cc), st=4 end of entire tile
    expected_sts = [
        0, 1, 0, 2,  # sub-block(mg=0, cc=0)
        0, 1, 0, 3,  # sub-block(mg=0, cc=1) — last cc in m-group 0
        0, 1, 0, 2,  # sub-block(mg=1, cc=0)
        0, 1, 0, 4,  # sub-block(mg=1, cc=1) — last cc, last mg
    ]
    for i, st in enumerate(expected_sts):
        _assert_st_at(output, i, st, "l2b_4x4_n2m2")

    print("  PASS: test_linear_to_blocked_4x4_n2_m2")


def test_blocked_to_linear_4x4_n2_m2():
    """
    4x4 tile, n=2, m=2 -> blocked to linear.
    Input arrives as sub-blocks:
      sb(mg=0,cc=0): tiles from rows 0,1 cols 0,1 -> indices 0,1,4,5
      sb(mg=0,cc=1): tiles from rows 0,1 cols 2,3 -> indices 2,3,6,7
      sb(mg=1,cc=0): tiles from rows 2,3 cols 0,1 -> indices 8,9,12,13
      sb(mg=1,cc=1): tiles from rows 2,3 cols 2,3 -> indices 10,11,14,15

    Output should be row-major: 0,1,2,3,4,5,...,15
    """
    cfg = PMUConfig(
        rows=4, cols=4, store_rank=1,
        parallel_mode=ParallelMode.BLOCKED_TO_LINEAR,
        n=2, m=2
    )
    output = simulate_pmu(cfg)
    assert len(output) == 16

    expected_indices = list(range(16))
    _assert_tile_sequence(output, expected_indices, "b2l_4x4_n2m2")

    # st=1 at end of each full row, st=2 at end of entire tile
    for i in range(16):
        expected_st = 2 if i == 15 else (1 if (i + 1) % 4 == 0 else 0)
        _assert_st_at(output, i, expected_st, "b2l_4x4_n2m2")

    print("  PASS: test_blocked_to_linear_4x4_n2_m2")


def test_linear_to_blocked_8x8_n4_m4():
    """8x8 tile, n=4, m=4 -> 16 sub-blocks of 2x2 each."""
    cfg = PMUConfig(
        rows=8, cols=8, store_rank=1,
        parallel_mode=ParallelMode.LINEAR_TO_BLOCKED,
        n=4, m=4
    )
    output = simulate_pmu(cfg)
    assert len(output) == 64

    # Verify first sub-block: mg=0, cc=0 -> rows 0,1, cols 0,1
    first_sb = [t.tile_index for t in output[:4]]
    assert first_sb == [0, 1, 8, 9], f"First sub-block: {first_sb}"

    print("  PASS: test_linear_to_blocked_8x8_n4_m4")


def test_roundtrip_identity():
    """L2B followed by B2L (or vice versa) should recover original order."""
    rows, cols, n, m = 8, 8, 2, 2

    cfg_l2b = PMUConfig(
        rows=rows, cols=cols, store_rank=1,
        parallel_mode=ParallelMode.LINEAR_TO_BLOCKED, n=n, m=m
    )
    l2b_output = simulate_pmu(cfg_l2b)
    l2b_indices = [t.tile_index for t in l2b_output]

    cfg_b2l = PMUConfig(
        rows=rows, cols=cols, store_rank=1,
        parallel_mode=ParallelMode.BLOCKED_TO_LINEAR, n=n, m=m
    )
    b2l_output = simulate_pmu(cfg_b2l)
    b2l_indices = [t.tile_index for t in b2l_output]

    assert b2l_indices == list(range(rows * cols)), "B2L should produce row-major order"

    b2l_of_l2b = set(l2b_indices)
    assert b2l_of_l2b == set(range(rows * cols)), "L2B should use all tile indices"

    print("  PASS: test_roundtrip_identity")


def test_repeat_subblock():
    """Repeat at sub-block level (repeat_rank=2) for L2B 4x4 n=2 m=2."""
    cfg = PMUConfig(
        rows=4, cols=4, store_rank=1,
        parallel_mode=ParallelMode.LINEAR_TO_BLOCKED,
        n=2, m=2,
        repeat_count=2, repeat_rank=2
    )
    output = simulate_pmu(cfg)
    # 4 sub-blocks, each repeated 2x = 8 sub-block emissions, 4 tiles each = 32
    assert len(output) == 32

    # First sub-block emitted twice
    sb0_first = [t.tile_index for t in output[:4]]
    sb0_second = [t.tile_index for t in output[4:8]]
    assert sb0_first == sb0_second == [0, 1, 4, 5]

    expected_sts = [
        0, 1, 0, 2,  0, 1, 0, 2,   # section 0 (st=2) x2
        0, 1, 0, 3,  0, 1, 0, 3,   # section 1 (st=3) x2
        0, 1, 0, 2,  0, 1, 0, 2,   # section 2 (st=2) x2
        0, 1, 0, 4,  0, 1, 0, 4,   # section 3 (st=4) x2
    ]
    for i, st in enumerate(expected_sts):
        _assert_st_at(output, i, st, "repeat_subblock")

    print("  PASS: test_repeat_subblock")


def test_repeat_promotes():
    """Repeat with promotes=True should increment st on last repeat."""
    cfg = PMUConfig(
        rows=4, cols=4, store_rank=1,
        parallel_mode=ParallelMode.LINEAR_TO_BLOCKED,
        n=2, m=2,
        repeat_count=2, repeat_rank=2, repeat_promotes=True
    )
    output = simulate_pmu(cfg)
    assert len(output) == 32

    # Last tile of first repeat of first sub-block: st preserved from original (2)
    assert output[3].stop_token == 2, f"Expected st=2, got {output[3].stop_token}"
    # Last tile of second (final) repeat of first sub-block: st=2+1=3 (promotes)
    assert output[7].stop_token == 3, f"Expected st=3, got {output[7].stop_token}"

    print("  PASS: test_repeat_promotes")


def test_non_square_16x8_n4_m2():
    """Non-square: 16 cols, 8 rows, n=4, m=2."""
    cfg = PMUConfig(
        rows=8, cols=16, store_rank=1,
        parallel_mode=ParallelMode.LINEAR_TO_BLOCKED,
        n=4, m=2
    )
    output = simulate_pmu(cfg)
    assert len(output) == 128

    chunk_cols = 16 // 4  # 4
    chunk_rows = 8 // 2   # 4
    sb_size = chunk_cols * chunk_rows  # 16

    def expected_sb_indices(mg, cc):
        row_base = mg * chunk_rows
        col_base = cc * chunk_cols
        return [((row_base + r) * 16) + col_base + c
                for r in range(chunk_rows) for c in range(chunk_cols)]

    def expected_sb_sts(boundary_st):
        sts = []
        for r in range(chunk_rows):
            for c in range(chunk_cols):
                if c == chunk_cols - 1 and r == chunk_rows - 1:
                    sts.append(boundary_st)
                elif c == chunk_cols - 1:
                    sts.append(1)
                else:
                    sts.append(0)
        return sts

    def get_sb(sb_idx):
        return output[sb_idx * sb_size : (sb_idx + 1) * sb_size]

    # Sub-block order: mg=0 cc=0..3, mg=1 cc=0..3
    # sb 0: mg=0,cc=0  sb 3: mg=0,cc=3  sb 4: mg=1,cc=0  sb 7: mg=1,cc=3

    # Check indices: first, last of mg=0, first of mg=1, last overall
    sb0 = get_sb(0)
    assert [t.tile_index for t in sb0] == expected_sb_indices(0, 0), "sb0 indices"

    sb3 = get_sb(3)
    assert [t.tile_index for t in sb3] == expected_sb_indices(0, 3), "sb3 indices"

    sb4 = get_sb(4)
    assert [t.tile_index for t in sb4] == expected_sb_indices(1, 0), "sb4 indices"

    sb7 = get_sb(7)
    assert [t.tile_index for t in sb7] == expected_sb_indices(1, 3), "sb7 indices"

    # Check stop tokens: boundary_st varies by position
    # cc<3: st=2, cc=3 not last mg: st=3, cc=3 last mg: st=4
    for i, st in enumerate(expected_sb_sts(2)):
        _assert_st_at(output, 0 * sb_size + i, st, "nonsquare_sb0")
    for i, st in enumerate(expected_sb_sts(3)):
        _assert_st_at(output, 3 * sb_size + i, st, "nonsquare_sb3_mg_end")
    for i, st in enumerate(expected_sb_sts(2)):
        _assert_st_at(output, 4 * sb_size + i, st, "nonsquare_sb4")
    for i, st in enumerate(expected_sb_sts(4)):
        _assert_st_at(output, 7 * sb_size + i, st, "nonsquare_sb7_tile_end")

    print("  PASS: test_non_square_16x8_n4_m2")


def test_edge_case_n1_m1():
    """n=1, m=1 in parallel mode should be identity."""
    cfg = PMUConfig(
        rows=4, cols=4, store_rank=1,
        parallel_mode=ParallelMode.LINEAR_TO_BLOCKED,
        n=1, m=1
    )
    output = simulate_pmu(cfg)
    assert len(output) == 16

    standard_cfg = PMUConfig(rows=4, cols=4, store_rank=1)
    standard_output = simulate_pmu(standard_cfg)

    for i in range(16):
        assert output[i].tile_index == standard_output[i].tile_index, \
            f"Index mismatch at {i}"

    # L2B with n=1,m=1: last tile gets st=4 (not st=2 like standard)
    for i in range(16):
        expected_st = 4 if i == 15 else (1 if (i + 1) % 4 == 0 else 0)
        _assert_st_at(output, i, expected_st, "edge_n1m1")

    print("  PASS: test_edge_case_n1_m1")


def test_single_row():
    """1x8, n=2, m=1: single row split into 2 chunks."""
    cfg = PMUConfig(
        rows=1, cols=8, store_rank=1,
        parallel_mode=ParallelMode.LINEAR_TO_BLOCKED,
        n=2, m=1
    )
    output = simulate_pmu(cfg)
    assert len(output) == 8

    # chunk 0: cols 0..3, chunk 1: cols 4..7
    expected = [0, 1, 2, 3, 4, 5, 6, 7]
    _assert_tile_sequence(output, expected, "single_row")

    # pos 3: end of sub-block(mg=0,cc=0) -> st=2
    # pos 7: end of entire tile (last cc, last mg) -> st=4
    _assert_st_at(output, 3, 2, "single_row")
    _assert_st_at(output, 7, 4, "single_row")

    print("  PASS: test_single_row")


def test_single_column():
    """8x1, n=1, m=2: single column split into 2 row groups."""
    cfg = PMUConfig(
        rows=8, cols=1, store_rank=1,
        parallel_mode=ParallelMode.LINEAR_TO_BLOCKED,
        n=1, m=2
    )
    output = simulate_pmu(cfg)
    assert len(output) == 8

    # m-group 0: rows 0..3 -> [0, 1, 2, 3]
    # m-group 1: rows 4..7 -> [4, 5, 6, 7]
    expected = [0, 1, 2, 3, 4, 5, 6, 7]
    _assert_tile_sequence(output, expected, "single_column")

    # chunk_cols=1, chunk_rows=4, n=1, m=2
    # Every tile: st>=1 (1-tile row-chunk)
    # pos 3: end of m-group 0 row (last cc, last row) -> st=3
    # pos 7: end of entire tile (last cc, last mg, last row) -> st=4
    _assert_st_at(output, 0, 1, "single_column")
    _assert_st_at(output, 3, 3, "single_column")
    _assert_st_at(output, 7, 4, "single_column")

    print("  PASS: test_single_column")


def run_all_tests():
    print("Running golden model tests...")
    test_standard_identity()
    test_linear_to_blocked_4x4_n2_m2()
    test_blocked_to_linear_4x4_n2_m2()
    test_linear_to_blocked_8x8_n4_m4()
    test_roundtrip_identity()
    test_repeat_subblock()
    test_repeat_promotes()
    test_non_square_16x8_n4_m2()
    test_edge_case_n1_m1()
    test_single_row()
    test_single_column()
    print("All tests passed!")


if __name__ == "__main__":
    run_all_tests()
