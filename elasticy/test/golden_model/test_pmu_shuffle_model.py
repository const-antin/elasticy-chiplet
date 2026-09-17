"""Specification examples and corner cases for the shuffle hardware oracle."""
import unittest
import random

from pmu_shuffle_model import PhysicalTile, Tile, shuffle, shuffle_physical


def downtile(tiles, rows, cols):
    result = []
    for tile in tiles:
        for row in range(rows):
            for col in range(cols):
                st = 0 if col + 1 < cols else 1
                if row + 1 == rows and col + 1 == cols:
                    st = tile.st + 2
                result.append(PhysicalTile((tile.payload, row, col), st, tile.st))
    return result


class ShuffleTests(unittest.TestCase):
    def test_spec_example(self):
        source = [Tile((i, i), 2 if i == 7 else i % 2) for i in range(8)]
        expected_ids = [0, 1, 2, 3, 6, 7, 2, 3, 4, 5, 0, 1, 4, 5, 6, 7]
        expected_st = [0, 1, 0, 1, 0, 2, 0, 1, 0, 2, 0, 1, 0, 1, 0, 3]
        self.assertEqual(shuffle(source, [0b1010, 0b0110, 0b1100, 0b1010], 2),
                         [Tile((i, i), st) for i, st in zip(expected_ids, expected_st)])

    def test_bucket_order_not_arrival_order(self):
        self.assertEqual(shuffle([Tile("high", 1), Tile("low", 2)], [1 << 127, 1], 2),
                         [Tile("low", 2), Tile("high", 3)])

    def test_all_128_buckets(self):
        self.assertEqual(shuffle([Tile(7, 2)], [(1 << 128) - 1], 2),
                         [Tile(7, 2)] * 127 + [Tile(7, 3)])

    def test_repeated_bucket_preserves_segment_boundaries(self):
        self.assertEqual(shuffle([Tile(1, 1), Tile(2, 1), Tile(3, 2)], [4, 4, 4], 2),
                         [Tile(1, 1), Tile(2, 1), Tile(3, 3)])

    def test_zero_mask_rejects_entirely_empty_group(self):
        with self.assertRaisesRegex(ValueError, "entirely empty"):
            shuffle([Tile(1, 2)], [0], 2)

    def test_dropped_final_item_keeps_region_boundary(self):
        self.assertEqual(shuffle([Tile(0, 0), Tile(1, 0), Tile(2, 1)], [4, 1, 0], 1),
                         [Tile(1, 1), Tile(0, 2)])

    def test_negative_mask_is_invalid(self):
        with self.assertRaises(ValueError):
            shuffle([Tile(1, 2)], [-1], 2)

    def test_higher_region_boundary(self):
        self.assertEqual(shuffle([Tile(1, 1), Tile(2, 5)], [1, 1], 2),
                         [Tile(1, 1), Tile(2, 6)])

    def test_multiple_regions_reset_bucket_state(self):
        self.assertEqual(shuffle([Tile(1, 2), Tile(2, 2), Tile(3, 4)], [8, 4, 1], 2),
                         [Tile(1, 3), Tile(2, 3), Tile(3, 5)])

    def test_rank_one_consumes_a_mask_per_tile(self):
        self.assertEqual(shuffle([Tile(1, 0), Tile(2, 1)], [2, 1], 1),
                         [Tile(2, 1), Tile(1, 2)])

    def test_inner_stops_preserved(self):
        self.assertEqual(shuffle([Tile(1, 0), Tile(2, 1), Tile(3, 2), Tile(4, 3)], [1, 1], 3),
                         [Tile(1, 0), Tile(2, 1), Tile(3, 2), Tile(4, 4)])

    def test_scalar_stream_has_no_downtiling_dimensions(self):
        source = [PhysicalTile(0, 0, 0), PhysicalTile(1, 0, 0), PhysicalTile(2, 1, 1)]
        self.assertEqual(shuffle_physical(source, [4, 1, 0], 1, inner_rank=0),
                         [PhysicalTile(1, 1, 1), PhysicalTile(0, 2, 2)])

    def test_empty_input(self):
        self.assertEqual(shuffle([], [], 2), [])

    def test_invalid_inputs(self):
        cases = [([], [], 0), ([Tile(1, 2)], [], 2), ([], [1], 2),
                 ([Tile(1, 1)], [1], 2), ([Tile(1, 2)], [-1], 2),
                 ([Tile(1, 2)], [1 << 128], 2), ([Tile(1, -1)], [1], 2)]
        for tiles, masks, rank in cases:
            with self.subTest(tiles=tiles, masks=masks, rank=rank):
                with self.assertRaises(ValueError):
                    shuffle(tiles, masks, rank)

    def test_promotion_covers_every_piece_of_final_logical_tile(self):
        source = downtile([Tile("a", 1), Tile("b", 2)], 2, 3)
        output = shuffle_physical(source, [2, 1], 2)
        self.assertEqual([t.t_st for t in output], [2] * 6 + [3] * 6)
        self.assertEqual([t.st for t in output], [0, 0, 1, 0, 0, 4, 0, 0, 1, 0, 0, 5])

    def test_original_region_close_moved_to_earlier_input_tile(self):
        source = downtile([Tile("first", 1), Tile("last", 4)], 1, 4)
        output = shuffle_physical(source, [1 << 127, 1], 2)
        self.assertEqual([t.t_st for t in output], [2] * 4 + [5] * 4)

    def test_randomized_shuffle_commutes_with_downtiling(self):
        rng = random.Random(7129)
        for case in range(150):
            rank = rng.randrange(1, 5)
            source, masks = [], []
            for region in range(rng.randrange(1, 5)):
                for segment in range(rng.randrange(1, 9)):
                    masks.append(rng.getrandbits(128) or 1)
                    size = 1 if rank == 1 else rng.randrange(1, 7)
                    for piece in range(size):
                        st = rank - 1 if piece == size - 1 else rng.randrange(rank - 1)
                        source.append(Tile((region, segment, piece), st))
                source[-1] = Tile(source[-1].payload, rank + rng.randrange(3))
            rows, cols = rng.randrange(1, 4), rng.randrange(1, 5)
            with self.subTest(case=case, rank=rank, rows=rows, cols=cols):
                self.assertEqual(shuffle_physical(downtile(source, rows, cols), masks, rank),
                                 downtile(shuffle(source, masks, rank), rows, cols))


if __name__ == "__main__":
    unittest.main()
