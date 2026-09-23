#!/usr/bin/env python3
"""Generate independent shuffle fixtures and run the file-driven Bluesim test.

Build first: make b_compile b_link TOPFILE=test/PMUShuffleTest.bsv TOPMODULE=mkPMUShuffleTest
Run: python3 test/run_shuffle_tests.py [--case NAME] [--output DIR]
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import random
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).parent / "golden_model"))
from pmu_shuffle_model import Tile, shuffle, local_mask


ROOT = Path(__file__).resolve().parents[1]


def lower(tiles, rows, cols):
    if rows == cols == 0:  # Scalar/control streams are not downtiled.
        return [(t.st << 132) | (t.st << 128) | t.payload for t in tiles]
    result = []
    for tile in tiles:
        for row in range(rows):
            for col in range(cols):
                st = 0 if col + 1 < cols else 1
                if row + 1 == rows and col + 1 == cols:
                    st = tile.st + 2
                payload = tile.payload * rows * cols + row * cols + col
                result.append((tile.st << 132) | (st << 128) | payload)
    return result


# Global masks are replayed from a fixed-width hex record. 512 bits covers the
# offset windows exercised below while keeping the fixture RegFiles small.
MASK_RECORD_BITS = 512


def zero_offset_cases():
    # Issue #72: multiple long rank-one items append to neighbor-hosted
    # bucket chains, unlike the single-segment throughput fixtures below.
    # Masks are torch.manual_seed(42), randperm(4)[:2], as in the report.
    row_masks = [12, 6, 9, 6, 6, 9, 12, 5, 12, 6, 3, 10, 9, 12, 3, 9]
    for batch in (4, 8, 12, 16):
        yield (f"row_spill_b{batch}",
               [Tile(i, 2 if i + 1 == batch else 0) for i in range(batch)],
               row_masks[:batch],
               1, 1, 128, 0, 0)
    yield ("row_spill_backpressure", [Tile(i, 2 if i == 7 else 0) for i in range(8)],
           row_masks[:8], 1, 1, 128, 3, 5)
    # Scalar items seal frame zero, exercising the separate head-link bank.
    # 160 one-frame pages exceed on-chip capacity despite only 160 payloads.
    yield ("short_row_spill", [Tile(i, 2 if i == 79 else 0) for i in range(80)],
           [3, 6, 12, 9] * 20, 1, 0, 0, 0, 3)
    yield "scalar_rank_one", [Tile(0, 0), Tile(1, 0), Tile(2, 1), Tile(3, 0), Tile(4, 2)], [4, 1, 0, 0, 4], 1, 0, 0, 3, 2
    yield "scalar_rank_two", [Tile(i, 2 if i == 7 else i % 2) for i in range(8)], [10, 6, 12, 10], 2, 0, 0, 3, 2
    yield "empty_streams", [], [], 1, 1, 1, 0, 0
    yield "dropped_items", [Tile(0, 0), Tile(1, 0), Tile(2, 1), Tile(3, 0), Tile(4, 2)], [4, 1, 0, 0, 4], 1, 2, 3, 3, 2
    yield "dropped_segments", [Tile(i, 3 if i == 11 else (2 if i % 3 == 2 else 0)) for i in range(12)], [0, 8, 1, 0], 3, 2, 2, 3, 2
    # One selector per logical tile, never one per physical piece. Distinct
    # adjacent masks expose premature selector advancement under backpressure.
    yield "logical_tile_masks", [Tile(i, 1 if i == 7 else 0) for i in range(8)], [1 << b for b in (127, 0, 64, 1, 127, 63, 0, 64)], 1, 2, 3, 3, 2
    yield "spec", [Tile(i, 2 if i == 7 else i % 2) for i in range(8)], [10, 6, 12, 10], 2, 2, 2, 0, 0
    for bucket in (0, 63, 64, 127):
        yield f"bucket_{bucket}", [Tile(1, 2)], [1 << bucket], 2, 1, 1, 0, 0
    yield "all_buckets", [Tile(1, 2)], [(1 << 128) - 1], 2, 1, 1, 0, 0
    yield "moved_boundary", [Tile(1, 1), Tile(2, 4)], [1 << 127, 1], 2, 2, 3, 0, 0
    yield "backpressure", [Tile(i, 2 if i == 31 else i % 2) for i in range(32)], [10, 6, 12, 10] * 4, 2, 2, 3, 3, 2
    yield "regions", [Tile(i, 2 + i % 3) for i in range(30)], [1 << (i % 7) for i in range(30)], 2, 1, 3, 3, 4
    for fanout in (1, 2, 4):
        # 32 logical tiles = 128 physical input beats: fanout four uses
        # only 512 frames, leaving capacity for allocator prefetch pages.
        # Filling all 1024 frames can spill because of those reservations.
        for size in (1, 8, 32, 64, 128, 384):
            if fanout == 4 and size == 384:
                size = 256  # Keep the buffered region within this PMU's 5120 frames.
            tiles = [Tile(i, 2 if i + 1 == size else 0) for i in range(size)]
            yield f"throughput_f{fanout}_n{size}", tiles, [(1 << fanout) - 1], 2, 1, 4, 0, 0
    rng = random.Random(811)
    for case in range(12):
        rank = rng.randrange(1, 5)
        tiles, masks = [], []
        for region in range(3):
            for segment in range(rng.randrange(1, 5)):
                masks.append(sum(1 << b for b in rng.sample(range(128), rng.randrange(1, 5))))
                count = 1 if rank == 1 else rng.randrange(1, 5)
                for piece in range(count):
                    tiles.append(Tile(len(tiles), rank - 1 if piece + 1 == count else 0))
            tiles[-1] = Tile(tiles[-1].payload, rank + rng.randrange(3))
        yield f"random_{case}", tiles, masks, rank, rng.randrange(1, 4), rng.randrange(1, 5), 3, 5


def offset_cases():
    """An index offset is a pure translation of the 128 local buckets.

    Local bucket b holds global expert index offset + b. Each fixture below
    reuses a zero-offset fixture's masks shifted up by the offset, and adds
    global indices below the window and at or above offset + 128 -- the experts
    owned by the other shuffles partitioning the same global mask stream. The
    expected output is therefore identical to the zero-offset case it mirrors.
    """
    def framed(mask, offset):
        # Frame the window with the experts owned by the neighbouring shuffles:
        # everything below it, and the first index above it.
        assert offset + 128 < MASK_RECORD_BITS, "window and its frame must fit one record"
        return (mask << offset) | ((1 << offset) - 1) | (1 << (offset + 128))

    spec_tiles = [Tile(i, 2 if i == 7 else i % 2) for i in range(8)]
    for offset in (1, 64, 128):
        yield (f"offset_spec_{offset}", spec_tiles,
               [framed(m, offset) for m in (10, 6, 12, 10)], 2, 2, 2, 0, 0, offset)
    # Local buckets 0 and 127 are the first and last expert of the window.
    for offset in (128, 383):
        yield (f"offset_edges_{offset}", [Tile(1, 2)],
               [framed(1 | (1 << 127), offset)], 2, 1, 1, 0, 0, offset)
    # One mask per logical tile, with independent input and output stalls.
    yield ("offset_logical_tile_masks", [Tile(i, 1 if i == 7 else 0) for i in range(8)],
           [framed(1 << b, 64) for b in (127, 0, 64, 1, 127, 63, 0, 64)], 1, 2, 3, 3, 2, 64)


def cases():
    for case in zero_offset_cases():
        yield (*case, 0)
    yield from offset_cases()


def write_hex(path, values, width):
    path.write_text("".join(f"{value:0{width}x}\n" for value in values))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case", action="append")
    parser.add_argument("--output", type=Path, default=ROOT / "build/shuffle-tests")
    parser.add_argument("--generate-only", action="store_true")
    parser.add_argument("--neighbor", action="store_true", help="Use the two-PMU test binary")
    parser.add_argument("--wrapper", action="store_true", help="Exercise production memory-unit port routing")
    args = parser.parse_args()
    if args.neighbor and args.wrapper:
        parser.error("choose either --neighbor or --wrapper")
    selected = [case for case in cases() if not args.case or case[0] in args.case]
    if not selected or (args.case and set(args.case) - {c[0] for c in selected}):
        parser.error("unknown case")
    summaries = []
    args.output.mkdir(parents=True, exist_ok=True)
    binary = "mkPMUShuffleNeighborTest_b_sim" if args.neighbor else "mkPMUShuffleTest_b_sim"
    if args.wrapper:
        binary = "mkPMUShuffleWrapperTest_b_sim"
    if not args.generate_only:
        paths = [ROOT / "build/bin" / binary, ROOT / "build/bin" / (binary + ".so")]
        paths += sorted((ROOT / "src").rglob("*.bsv"))
        paths += [Path(__file__).resolve(), ROOT / "test/PMUShuffleTest.bsv",
                  ROOT / "test/PMUShuffleWrapper.bsv", ROOT / "test/golden_model/pmu_shuffle_model.py"]
        hashes = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
        (args.output / "provenance.json").write_text(json.dumps(hashes, indent=2) + "\n")
    for name, tiles, masks, rank, rows, cols, in_gap, out_gap, offset in selected:
        directory = args.output.resolve() / name
        directory.mkdir(parents=True, exist_ok=True)
        inputs = lower(tiles, rows, cols)
        expected = lower(shuffle(tiles, masks, rank, offset), rows, cols)
        if max(len(inputs), len(expected), len(masks)) > 65536:
            raise ValueError("fixture exceeds hardware test address range")
        if any(mask >= 1 << MASK_RECORD_BITS for mask in masks):
            # A wider record would silently load as a malformed (zero) mask.
            raise ValueError("mask exceeds the fixture mask record width")
        write_hex(directory / "shuffle_input.hex", inputs, 34)
        index_records, bucket_records = [], []
        buckets, mask_index, total = {}, 0, 0
        for tile in tiles:
            global_mask = masks[mask_index]
            mask = local_mask(global_mask, offset)
            for bucket in range(128):
                if mask & (1 << bucket):
                    buckets[bucket] = buckets.get(bucket, 0) + max(1, rows * cols)
            if tile.st >= rank - 1:
                stop = tile.st - (rank - 1)
                index_records.append((stop << 516) | (stop << 512) | global_mask)
                mask_index += 1
            if tile.st >= rank:
                for bucket in sorted(buckets):
                    stop = tile.st - (rank - 1) if bucket == max(buckets) else 0
                    total += buckets[bucket]
                    bucket_records.append((total << 136) | (stop << 132) | (stop << 128) | (1 << bucket))
                buckets = {}
        write_hex(directory / "shuffle_masks.hex", index_records, 130)
        write_hex(directory / "shuffle_expected_masks.hex", bucket_records, 42)
        write_hex(directory / "shuffle_expected.hex", expected, 34)
        spill_case = name.startswith(("throughput", "row_spill"))
        expect_neighbor = args.neighbor and spill_case and len(expected) > 1024
        expect_offchip = spill_case and len(expected) > (2048 if args.neighbor else 1024)
        if name == "short_row_spill":
            expect_neighbor = args.neighbor
            expect_offchip = not args.neighbor
        bucket_count = max(1, max((local_mask(m, offset) for m in masks), default=0).bit_length())
        physical_rank = rank if rows == cols == 0 else rank + 2
        config = [len(inputs), len(masks), len(expected), rank | (physical_rank << 16) | (bucket_count << 24), in_gap, out_gap,
                  int(expect_neighbor) | (int(expect_offchip) << 1), len(bucket_records), offset]
        write_hex(directory / "shuffle_config.hex", [sum(v << (32 * i) for i, v in enumerate(config))], 72)
        if args.generate_only:
            continue
        with (directory / "simulation.log").open("w") as log:
            run = subprocess.run([str(ROOT / "build/bin" / binary)], cwd=directory,
                                 env={**os.environ, "LC_ALL": "C"}, stdout=log,
                                 stderr=subprocess.STDOUT, timeout=180)
        output = (directory / "simulation.log").read_text()
        match = re.search(r"PASS shuffle inputs=(\d+) outputs=(\d+) first=(\d+) last=(\d+)", output)
        if run.returncode or not match or "FAIL" in output:
            print(f"FAIL {name}: {directory / 'simulation.log'}", flush=True)
            return 1
        ni, no, first, last = map(int, match.groups())
        summary = dict(case=name, inputs=ni, outputs=no, first=first, end=last)
        timing = re.search(r"SHUFFLE_TIMING input_first=(\d+) input_last=(\d+) output_first=(\d+) output_last=(\d+)", output)
        if timing:
            input_first, input_last, output_first, output_last = map(int, timing.groups())
            summary.update(input_first=input_first, input_last=input_last,
                           output_first=output_first, output_last=output_last)
            if input_last > input_first:
                summary["input_flits_per_cycle"] = ni / (input_last - input_first)
                summary["copies_per_store_cycle"] = no / (input_last - input_first)
            if output_last > output_first:
                summary["output_flits_per_cycle"] = no / (output_last - output_first)
        summaries.append(summary)
        # These resident cases isolate replication from spill. Judge fill
        # bandwidth in destination copies, not incoming beats: fanout k
        # necessarily caps input throughput at approximately 1/k.
        if name in {f"throughput_f{k}_n32" for k in (1, 2, 4)}:
            spill = re.search(r"SHUFFLE_SPILL neighbor_stores=(\d+) local_offchip=(\d+) neighbor_offchip=(\d+)", output)
            if spill is None or any(map(int, spill.groups())):
                print(f"FAIL {name}: resident throughput case spilled or lacked spill telemetry", flush=True)
                return 1
            summary["throughput_floor"] = 0.90
            for metric in ("copies_per_store_cycle", "output_flits_per_cycle"):
                if summary.get(metric, 0) < summary["throughput_floor"]:
                    (args.output / "results.json").write_text(json.dumps(summaries, indent=2) + "\n")
                    print(f"FAIL {name}: {metric}={summary.get(metric)} below 0.90", flush=True)
                    return 1
        print(f"PASS {name}: inputs={ni} outputs={no} cycles={last}", flush=True)
        (args.output / "results.json").write_text(json.dumps(summaries, indent=2) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
