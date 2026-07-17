n = 4


class LinkedListNode:
    def __init__(self, data, next=None):
        self.data = data
        self.next = next


def build_row_chains(matrix):
    """Build a linked list chain per row from a 2D matrix."""
    chains = []
    for row in matrix:
        head = None
        for elem in reversed(row):
            head = LinkedListNode(elem, head)
        chains.append(head)
    return chains


def read_burst(head, count):
    """Read `count` elements from a linked list head, return (elements, new_head)."""
    elems = []
    for _ in range(count):
        assert head is not None, "Chain exhausted"
        elems.append(head.data)
        head = head.next
    return elems, head


class RetileUnit:
    """
    Programmable multi-head read controller for linked-list memory.

    Supports gather (small→large) and scatter (large→small) retiling
    using only head pointer management — no data buffer.
    """

    def __init__(self, max_heads=4):
        self.max_heads = max_heads
        self.heads = [None] * max_heads
        self.saved = {}

    def activate_heads(self, chains, head_indices):
        """Point heads at the given chains."""
        for h, chain_idx in enumerate(head_indices):
            self.heads[h] = chains[chain_idx]

    def save_head(self, head_idx, label):
        """Save current head position for later restore."""
        self.saved[label] = self.heads[head_idx]

    def restore_head(self, head_idx, label):
        """Restore a previously saved head position."""
        self.heads[head_idx] = self.saved[label]

    def read_tile(self, n_heads, burst):
        """
        Read one tile: `burst` elements from each of `n_heads` active heads.
        Returns tile as list of lists (one sub-list per head).
        """
        tile = []
        for h in range(n_heads):
            elems, self.heads[h] = read_burst(self.heads[h], burst)
            tile.append(elems)
        return tile


def flatten_tile(tile):
    """Flatten a tile (list of lists) into a single list."""
    return [e for row in tile for e in row]


# ---------------------------------------------------------------------------
# Test helpers
# ---------------------------------------------------------------------------

def make_matrix():
    return [[f"a_{i}_{j}" for j in range(n)] for i in range(n)]


def verify(label, got, expected):
    flat_got = flatten_tile(got) if isinstance(got[0], list) else got
    ok = flat_got == expected
    status = "PASS" if ok else "FAIL"
    print(f"  {label}: {status}")
    print(f"    got:      {flat_got}")
    print(f"    expected: {expected}")
    if not ok:
        raise AssertionError(f"{label} failed")


# ---------------------------------------------------------------------------
# Example 1: 1x1 → 2x2 (gather, 2 heads, burst=2)
# ---------------------------------------------------------------------------

def test_1x1_to_2x2():
    print("\n=== Example 1: 1x1 → 2x2 (gather, 2 heads, burst=2) ===")
    a = make_matrix()
    chains = build_row_chains(a)
    unit = RetileUnit()

    # Tile row 0: tiles (0,0) and (0,1)
    unit.activate_heads(chains, [0, 1])

    tile_00 = unit.read_tile(n_heads=2, burst=2)
    verify("tile(0,0)", tile_00, ["a_0_0", "a_0_1", "a_1_0", "a_1_1"])

    tile_01 = unit.read_tile(n_heads=2, burst=2)
    verify("tile(0,1)", tile_01, ["a_0_2", "a_0_3", "a_1_2", "a_1_3"])

    # Tile row 1: tiles (1,0) and (1,1)
    unit.activate_heads(chains, [2, 3])

    tile_10 = unit.read_tile(n_heads=2, burst=2)
    verify("tile(1,0)", tile_10, ["a_2_0", "a_2_1", "a_3_0", "a_3_1"])

    tile_11 = unit.read_tile(n_heads=2, burst=2)
    verify("tile(1,1)", tile_11, ["a_2_2", "a_2_3", "a_3_2", "a_3_3"])

    print("  All 1x1→2x2 tiles correct.\n")


# ---------------------------------------------------------------------------
# Example 2: 1x1 → 4x4 (gather, 4 heads, burst=4)
# ---------------------------------------------------------------------------

def test_1x1_to_4x4():
    print("\n=== Example 2: 1x1 → 4x4 (gather, 4 heads, burst=4) ===")
    a = make_matrix()
    chains = build_row_chains(a)
    unit = RetileUnit()

    unit.activate_heads(chains, [0, 1, 2, 3])
    tile = unit.read_tile(n_heads=4, burst=4)

    expected = [
        "a_0_0", "a_0_1", "a_0_2", "a_0_3",
        "a_1_0", "a_1_1", "a_1_2", "a_1_3",
        "a_2_0", "a_2_1", "a_2_2", "a_2_3",
        "a_3_0", "a_3_1", "a_3_2", "a_3_3",
    ]
    verify("tile(full 4x4)", tile, expected)
    print("  All 1x1→4x4 tiles correct.\n")


# ---------------------------------------------------------------------------
# Example 3: 2x2 → 1x1 (scatter via write-demux then sequential read)
# ---------------------------------------------------------------------------

def test_2x2_to_1x1():
    print("\n=== Example 3: 2x2 → 1x1 (scatter, write to chains then read rows) ===")

    # Simulate receiving 2x2 tiles and writing them to per-row chains
    tiles_in = [
        ["a_0_0", "a_0_1", "a_1_0", "a_1_1"],  # tile(0,0)
        ["a_0_2", "a_0_3", "a_1_2", "a_1_3"],  # tile(0,1)
        ["a_2_0", "a_2_1", "a_3_0", "a_3_1"],  # tile(1,0)
        ["a_2_2", "a_2_3", "a_3_2", "a_3_3"],  # tile(1,1)
    ]

    tile_size = 2
    row_data = {i: [] for i in range(n)}

    for t_idx, tile in enumerate(tiles_in):
        i_tile = t_idx // (n // tile_size)
        for d in range(tile_size):
            row_idx = i_tile * tile_size + d
            start = d * tile_size
            row_data[row_idx].extend(tile[start:start + tile_size])

    # Build chains from the demuxed row data
    chains = build_row_chains([row_data[i] for i in range(n)])
    unit = RetileUnit()

    # Read back as 1x1 (full rows)
    for i in range(n):
        unit.activate_heads(chains, [i])
        row_out, unit.heads[0] = read_burst(chains[i], n)
        expected = [f"a_{i}_{j}" for j in range(n)]
        verify(f"row {i}", row_out, expected)

    print("  All 2x2→1x1 rows correct.\n")


# ---------------------------------------------------------------------------
# Example 4: 4x4 → 2x2 (scatter, save/restore heads)
# ---------------------------------------------------------------------------

def test_4x4_to_2x2():
    print("\n=== Example 4: 4x4 → 2x2 (scatter, 2 heads, save/restore) ===")
    a = make_matrix()
    chains = build_row_chains(a)
    unit = RetileUnit()

    # Sub-tile (0,0): rows 0,1, cols 0,1
    unit.activate_heads(chains, [0, 1])
    tile_00 = unit.read_tile(n_heads=2, burst=2)
    verify("tile(0,0)", tile_00, ["a_0_0", "a_0_1", "a_1_0", "a_1_1"])

    # Heads now point to col 2 of rows 0,1 — save for tile(0,1)
    unit.save_head(0, "r0_mid")
    unit.save_head(1, "r1_mid")

    # Sub-tile (0,1): rows 0,1, cols 2,3
    unit.restore_head(0, "r0_mid")
    unit.restore_head(1, "r1_mid")
    tile_01 = unit.read_tile(n_heads=2, burst=2)
    verify("tile(0,1)", tile_01, ["a_0_2", "a_0_3", "a_1_2", "a_1_3"])

    # Sub-tile (1,0): rows 2,3, cols 0,1
    unit.activate_heads(chains, [2, 3])
    tile_10 = unit.read_tile(n_heads=2, burst=2)
    verify("tile(1,0)", tile_10, ["a_2_0", "a_2_1", "a_3_0", "a_3_1"])

    # Sub-tile (1,1): rows 2,3, cols 2,3 — heads already at col 2
    tile_11 = unit.read_tile(n_heads=2, burst=2)
    verify("tile(1,1)", tile_11, ["a_2_2", "a_2_3", "a_3_2", "a_3_3"])

    print("  All 4x4→2x2 tiles correct.\n")


# ---------------------------------------------------------------------------
# Example 5: 2x2 → 4x4 (gather from 2x2-tiled chains)
# ---------------------------------------------------------------------------

def test_2x2_to_4x4():
    print("\n=== Example 5: 2x2 → 4x4 (gather, 4 heads, burst=4) ===")
    a = make_matrix()
    chains = build_row_chains(a)
    unit = RetileUnit()

    # Need all 4 rows simultaneously
    unit.activate_heads(chains, [0, 1, 2, 3])
    tile = unit.read_tile(n_heads=4, burst=4)

    expected = [
        "a_0_0", "a_0_1", "a_0_2", "a_0_3",
        "a_1_0", "a_1_1", "a_1_2", "a_1_3",
        "a_2_0", "a_2_1", "a_2_2", "a_2_3",
        "a_3_0", "a_3_1", "a_3_2", "a_3_3",
    ]
    verify("tile(full 4x4)", tile, expected)
    print("  All 2x2→4x4 tiles correct.\n")


# ---------------------------------------------------------------------------
# Run all
# ---------------------------------------------------------------------------

if __name__ == "__main__":
    test_1x1_to_2x2()
    test_1x1_to_4x4()
    test_2x2_to_1x1()
    test_4x4_to_2x2()
    test_2x2_to_4x4()
    print("All tests passed!")
