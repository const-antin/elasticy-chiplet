import sys
import shlex
import tempfile
import unittest
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
from threading import Event, Timer

import membench


def save(cycle, port=0, xy=(4, 9), payload="Tag_Tile 'h123"):
    return (f"[CC: {cycle:5}] VC Interconnect -> CU [Port {port}] (5, 9) "
            f"to ({xy[0]}, {xy[1]}): Flit: ChannelMessage {{ body: Tag_Data "
            f"{{ tpl_1: {payload}, tpl_2: 0, tpl_3: 0 }} }}\n")


def read(cycle, payload="Tag_Tile 'h123"):
    return (f"[CC: {cycle}] Printer received message: ChannelMessage {{ "
            f"body: Tag_Data {{ tpl_1: {payload}, tpl_2: 0, tpl_3: 0 }} }}\n")


class MeasurementTests(unittest.TestCase):
    def test_parameterized_program_changes_only_requested_constants(self):
        source = "typedef 8 NUM_TILES_PER_GROUP;\nconfig { storage_limit: 2, rank: 2 }"
        self.assertEqual(membench.parameterize(source, 1024, 20),
                         "typedef 1024 NUM_TILES_PER_GROUP;\nconfig { storage_limit: 20, rank: 2 }")
        with self.assertRaises(ValueError):
            membench.parameterize("typedef 8 NUM_TILES_PER_GROUP;", 1, 2)

    def test_bluespec_fshow_payload_format(self):
        body = "body: tagged Tag_Data <tagged Tag_Tile 'h0000, 1, 'h0>"
        lines = [f"[CC: {cycle}] VC Interconnect -> CU [Port  0] (5, 9) to (4, 9): Flit: ChannelMessage {{ {body} }}"
                 for cycle in (10, 11)]
        lines += [f"[CC: {cycle}] Printer received message: ChannelMessage {{ {body} }}"
                  for cycle in (20, 21)]
        lines.append("Printer received end token")
        self.assertEqual(membench.measure(lines)["save"]["throughput"], 1.0)

    def test_filters_ports_and_control_but_includes_interchunk_gaps(self):
        lines = [save(1, port=1), save(2, xy=(2, 9)), save(3, payload="Tag_Ref 12"),
                 save(10), save(11), save(99, payload="Tag_EndToken"), save(110),
                 read(20), read(21), read(22, payload="Tag_EndToken"), read(120),
                 "[CC: 121] Printer received end token\n", read(130)]
        result = membench.measure(lines)
        self.assertEqual(result["save"], {"count": 3, "first_cycle": 10,
                         "last_cycle": 110, "throughput": 3 / 101})
        self.assertEqual(result["read"]["throughput"], 3 / 101)

    def test_rejects_incomplete_or_mismatched_logs(self):
        for lines in ([save(1), save(2), read(3), read(4)],
                      [save(1), save(2), read(3), "Printer received end token"]):
            with self.assertRaises(ValueError):
                membench.measure(lines)

    def test_single_cycle_span_is_undefined(self):
        with self.assertRaises(ValueError):
            membench.measure([save(1), read(3), "Printer received end token"])

    def test_retile_group_timing_preserves_intergroup_gap(self):
        cycles = list(range(1000, 1032)) + list(range(2000, 2032))
        lines = [read(c) for c in cycles] + [membench.END]
        groups = membench.measure_retile_groups(lines, 2)["groups"]
        self.assertEqual(len(groups), 2)
        self.assertEqual(groups[0]["throughput"], 1.0)
        self.assertEqual(groups[0]["idle_cycles_within_group"], 0)
        self.assertIsNone(groups[0]["idle_cycles_before_group"])
        self.assertEqual(groups[1]["idle_cycles_before_group"], 968)
        full = membench.measure([save(c) for c in range(64)] + lines)
        self.assertEqual(full["read"]["throughput"], 64 / 1032)
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            membench.measure_retile_groups(lines[:-2] + [membench.END], 2)

    def test_runtime_conflicts_are_failures_even_with_correct_counts(self):
        for error in ('Error: runtime rule conflict (R0002)', 'FAIL fixture timeout', '[10] PMU FATAL: out of storage'):
            with self.assertRaisesRegex(ValueError, 'Simulation reported an error'):
                membench.measure([save(1), save(2), read(3), error, read(4), membench.END])

    def test_threshold_boundaries(self):
        self.assertEqual([membench.point_color(x) for x in [0.89, 0.9, 0.989, 0.99, 1.1]],
                         ["red", "yellow", "yellow", "green", "green"])


class RunnerTests(unittest.TestCase):
    def test_payload_check_catches_corruption_and_reordering_with_equal_counts(self):
        inputs = [save(i, payload=f"Tag_Tile 'h{i:x}") for i in range(4)]
        for order in ([0, 1, 2, 3], [1, 0, 2, 3], [0, 1, 2, 9]):
            lines = inputs + [read(i + 10, payload=f"Tag_Tile 'h{x:x}")
                              for i, x in enumerate(order)] + [membench.END]
            if order == [0, 1, 2, 3]:
                self.assertEqual(membench.validate_payloads(lines, 2, "baseline")["checked_flits"], 4)
            else:
                with self.assertRaisesRegex(ValueError, "payload mismatch"):
                    membench.validate_payloads(lines, 2, "baseline")

    def test_repeat_payload_check_replays_chunks_not_individual_tiles(self):
        inputs = [save(i, payload=f"Tag_Tile 'h{i:x}") for i in range(4)]
        for order, valid in (([0, 1] * 4 + [2, 3] * 4, True),
                             ([0] * 4 + [1] * 4 + [2] * 4 + [3] * 4, False)):
            lines = inputs + [read(i + 10, payload=f"Tag_Tile 'h{x:x}")
                              for i, x in enumerate(order)] + [membench.END]
            if valid:
                self.assertEqual(membench.validate_payloads(lines, 2, "repeat")["status"], "passed")
            else:
                with self.assertRaisesRegex(ValueError, "payload mismatch"):
                    membench.validate_payloads(lines, 2, "repeat")

    def test_passthrough_oracles_are_the_identity_on_payloads_and_boundaries(self):
        """Cut-through forwards each tile once, keeping its own st and t_st.

        That makes both oracles the identity, so the only thing worth pinning is
        that they still reject a run which reorders tiles or rewrites a boundary
        -- otherwise "passthrough passed" would be unfalsifiable.
        """
        def flit(cycle, value, st, tst, port):
            body = f"Tag_Data <tagged Tag_Tile 'h{value:x}, {st}, {tst}>"
            if port == "save":
                return (f"[CC: {cycle}] VC Interconnect -> CU [Port  0] (5, 9) to (4, 9): "
                        f"Flit: ChannelMessage {{ body: {body} }}\n")
            return f"[CC: {cycle}] Printer received message: ChannelMessage {{ body: {body} }}\n"

        # One tile per chunk, so 32 saves is a whole stream; st closes every chunk.
        stream = [(value, 1 if value % 4 == 3 else 0, 1 if value % 4 == 3 else 0)
                  for value in range(membench.CHUNKS)]
        saves = [flit(i, *tile, "save") for i, tile in enumerate(stream)]
        reads = [flit(100 + i, *tile, "read") for i, tile in enumerate(stream)]
        lines = saves + reads + [f"[CC: 200] {membench.END}\n"]
        self.assertEqual(membench.validate_payloads(lines, 1, "passthrough")["checked_flits"],
                         membench.CHUNKS)
        self.assertEqual(membench.validate_boundaries(lines, 1, "passthrough")["checked_flits"],
                         membench.CHUNKS)
        swapped = saves + [reads[1], reads[0]] + reads[2:] + [f"[CC: 200] {membench.END}\n"]
        with self.assertRaisesRegex(ValueError, "payload mismatch"):
            membench.validate_payloads(swapped, 1, "passthrough")
        # A boundary the PMU invented or dropped is a failure, not a slow run.
        promoted = saves + reads[:-1] + [flit(131, stream[-1][0], 2, 1, "read")]
        promoted.append(f"[CC: 200] {membench.END}\n")
        with self.assertRaisesRegex(ValueError, "Stop-token mismatch"):
            membench.validate_boundaries(promoted, 1, "passthrough")

    def test_unknown_payload_oracle_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "No payload oracle"):
            membench.validate_payloads([], 2, "unknown")

    def test_accumulation_wraps_lanes_without_carry(self):
        self.assertEqual(membench.add_payloads([("Tile", 0x8f), ("Tile", 0x91)], 4),
                         ("Tile", 0x10))
        self.assertEqual(membench.add_payloads([("Tile", 0), ("Tile", 0)], 4), ("Tile", 0))

    def test_accumulation_oracles_use_correct_reduction_axis(self):
        inputs = [1, 2, 3, 4, 5, 6, 7, 8]
        for mode, output in (("accum_chunk", [3, 7, 11, 15]),
                             ("accum_group", [0, 4])):
            lines = [save(i, payload=f"Tag_Tile 'h{x:x}") for i, x in enumerate(inputs)]
            lines += [read(i + 100, payload=f"Tag_Tile 'h{x:x}") for i, x in enumerate(output)]
            lines.append(membench.END)
            self.assertEqual(membench.validate_payloads(lines, 2, mode)["status"], "passed")
            lines[8] = read(100, payload="Tag_Tile 'hff")
            with self.assertRaisesRegex(ValueError, "payload mismatch"):
                membench.validate_payloads(lines, 2, mode)

    def test_retile_order_matches_documented_four_by_four_example(self):
        self.assertEqual(membench.retile_indices(4, 4, 2, 2),
                         [0, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15])

    def test_retile_oracles_check_both_directions(self):
        # 32x2 with two row groups and two column chunks: each block is
        # a 16-row column. Explicit order is independent of retile_indices.
        blocked = list(range(0, 32, 2)) + list(range(1, 32, 2))
        blocked += list(range(32, 64, 2)) + list(range(33, 64, 2))
        linear = list(range(64))
        for mode, inputs, outputs in (("retile_l2b", linear, blocked),
                                      ("retile_b2l", blocked, linear)):
            lines = [save(i, payload=f"Tag_Tile 'h{x:x}") for i, x in enumerate(inputs)]
            lines += [read(i + 100, payload=f"Tag_Tile 'h{x:x}") for i, x in enumerate(outputs)]
            lines.append(membench.END)
            self.assertEqual(membench.validate_payloads(lines, 2, mode)["checked_flits"], 64)
            lines[64], lines[65] = lines[65], lines[64]
            with self.assertRaisesRegex(ValueError, "payload mismatch"):
                membench.validate_payloads(lines, 2, mode)

    def test_large_retile_oracle_uses_four_column_blocks(self):
        # Decode flattened [4,4,8,128] positions with arithmetic, independently
        # of the traversal loops in retile_indices.
        total = 32 * 512
        linear = list(range(total))
        blocked = [((i // 4096) * 8 + (i // 128) % 8) * 512
                   + ((i // 1024) % 4) * 128 + i % 128 for i in range(total)]
        self.assertEqual(blocked[1024], 128)
        for mode, inputs, outputs in (("retile_l2b", linear, blocked),
                                      ("retile_b2l", blocked, linear)):
            lines = [save(i, payload=f"Tag_Tile 'h{x:x}") for i, x in enumerate(inputs)]
            lines += [read(i + total, payload=f"Tag_Tile 'h{x:x}")
                      for i, x in enumerate(outputs)]
            lines.append(membench.END)
            self.assertEqual(membench.validate_payloads(lines, 512, mode)["checked_flits"], total)

    def test_simulation_rejects_a_wrong_point_instruction_stream(self):
        with tempfile.TemporaryDirectory() as tmp:
            point = Path(tmp)
            runtime = point / "runtime"
            runtime.mkdir()
            (runtime / "Makefile").write_text(f"b_sim:\n\t@{shlex.quote(sys.executable)} -u emit.py\n")
            (runtime / "emit.py").write_text("from pathlib import Path\nimport time\n"
                                             "print(Path('input.log').read_text())\ntime.sleep(30)\n")
            (runtime / "input.log").write_text(save(1) + save(2) + read(3) + read(4)
                                               + "Printer received end token\n")
            with self.assertRaisesRegex(ValueError, "Expected 32 save data flits, observed 2"):
                membench.simulate_point(point, 1, 3, Event())

    def test_concurrent_commands_read_distinct_instruction_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            command = [sys.executable, "-u", "-c",
                       "from pathlib import Path; import time; "
                       "print(Path('instructions.hex').read_text()); "
                       "print('Printer received end token'); time.sleep(30)"]
            with ThreadPoolExecutor(max_workers=2) as pool:
                futures = []
                for value in ("program one", "program two"):
                    point = root / value
                    point.mkdir()
                    (point / "instructions.hex").write_text(value)
                    runtime = membench.prepare_runtime(root, point)
                    futures.append(pool.submit(membench.run_logged, command, runtime,
                                               point / "run.log", 3, True))
                for future in futures:
                    future.result()
            for value in ("program one", "program two"):
                self.assertEqual((root / value / "run.log").read_text().splitlines()[0], value)

    def test_cancellation_stops_running_command(self):
        with tempfile.TemporaryDirectory() as tmp:
            cancel = Event()
            timer = Timer(0.1, cancel.set)
            timer.start()
            try:
                with self.assertRaisesRegex(RuntimeError, "Cancelled"):
                    membench.run_logged([sys.executable, "-c", "import time; time.sleep(30)"],
                                        Path(tmp), Path(tmp) / "run.log", 3, cancel=cancel)
            finally:
                timer.join()

    def test_runtime_has_private_instruction_snapshot(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "root"
            point = root / "results" / "point"
            point.mkdir(parents=True)
            (root / "instructions.hex").write_text("later program")
            (point / "instructions.hex").write_text("this point")
            runtime = membench.prepare_runtime(root, point)
            (root / "instructions.hex").write_text("changed again")
            self.assertEqual((runtime / "instructions.hex").read_text(), "this point")
            self.assertEqual((runtime / "build").resolve(), (root / "build").resolve())

    def test_stops_process_at_marker_and_keeps_log(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "run.log"
            command = [sys.executable, "-u", "-c",
                       "import time; print('Printer received end token'); time.sleep(30)"]
            membench.run_logged(command, Path(tmp), log, 3, stop_at_end=True)
            self.assertIn("Printer received end token", log.read_text())

    def test_timeout_and_early_exit_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            for code in ["import time; time.sleep(30)", "print('no marker')"]:
                with self.assertRaises(RuntimeError):
                    membench.run_logged([sys.executable, "-u", "-c", code],
                                        Path(tmp), Path(tmp) / "run.log", 0.2,
                                        stop_at_end=True)


class ModeTests(unittest.TestCase):
    """The accum / repeat / retile sweeps required to close the PMU issue.

    These specialise the same PMUMaxPerformance program the baseline sweep uses,
    so they are checked against the real committed program rather than a stub:
    a field that silently fails to substitute would otherwise measure the
    baseline again and look like a passing mode.
    """

    @classmethod
    def setUpClass(cls):
        cls.source = (membench.ROOT / membench.PROGRAM).read_text()

    def test_baseline_mode_is_the_unparameterized_default(self):
        for tiles in (1, 8, 1024):
            for limit in (2, 20):
                self.assertEqual(membench.parameterize(self.source, tiles, limit),
                                 membench.parameterize(self.source, tiles, limit, "baseline"))

    def test_every_mode_specialises_the_real_program(self):
        for mode, spec in membench.MODES.items():
            with self.subTest(mode=mode):
                out = membench.parameterize(self.source, 8, spec["limits"][0], mode)
                self.assertIn("typedef 8 NUM_TILES_PER_GROUP;", out)
                if mode != "baseline":
                    self.assertNotEqual(out, self.source,
                                        f"mode {mode} left the program unchanged")
                # Bufferize rank is whatever the mode asks for, and only one exists.
                self.assertEqual(len(membench.BUFFER_RANK.findall(out)), 1)
                if mode.startswith("accum"):
                    self.assertIn("accum_rank: tagged Valid", out)
                    self.assertNotIn("accum_rank: tagged Invalid", out)
                if mode == "repeat":
                    self.assertIn(f"count: {membench.REPEAT_COUNT}, rank: 1", out)
                if mode.startswith("retile"):
                    self.assertIn("parallel: tagged Valid ParallelConfig", out)
                    self.assertNotIn("parallel: tagged Invalid", out)
                # Passthrough is the only mode that turns the flag on; every other
                # mode must leave the program's plain-bufferize path alone.
                self.assertIn("passthrough: True" if mode == "passthrough" else "passthrough: False", out)

    def test_modes_that_reshape_rewrite_both_shapes_consistently(self):
        for mode, spec in membench.MODES.items():
            if spec["shape"] is None:
                continue
            with self.subTest(mode=mode):
                out = membench.parameterize(self.source, 8, spec["limits"][0], mode)
                literal = membench.shape_literal(spec["shape"])
                self.assertIn(f"tensor_shape: {literal}", out)
                self.assertIn(f"out_shape: {literal}", out)
                # The stride vector is left alone on purpose: AR_Linear emits a
                # synthetic tile counter, so stride affects neither payload nor rate.
                self.assertIn("stride: vecFromListPad(Cons(10368,", out)

    def test_substitution_failure_is_an_error_not_a_silent_baseline(self):
        # A program missing the field a mode needs must fail loudly.
        stripped = self.source.replace("accum_rank: tagged Invalid", "accum_rank: tagged Valid 7")
        with self.assertRaisesRegex(ValueError, "accum_rank"):
            membench.parameterize(stripped, 8, 2, "accum_chunk")

    def test_expected_flit_counts_per_mode(self):
        expectations = {
            "baseline":    (32 * 8, 32 * 8),
            "accum_chunk": (32 * 8, 32),                       # N tiles -> 1, per chunk
            "accum_group": (32 * 8, membench.ACCUM_GROUPS * 8),  # 4 chunks -> 1, per group
            "repeat":      (32 * 8, membench.REPEAT_COUNT * 32 * 8),
            "passthrough": (32 * 8, 32 * 8),                   # one tile in, one out
            "retile_l2b":  (32 * 8, 32 * 8),                   # a permutation
            "retile_b2l":  (32 * 8, 32 * 8),
        }
        self.assertEqual(set(expectations), set(membench.MODES))
        for mode, (want_save, want_read) in expectations.items():
            with self.subTest(mode=mode):
                spec = membench.MODES[mode]
                self.assertEqual(spec["save"](8), want_save)
                self.assertEqual(spec["read"](8), want_read)

    def test_measure_accepts_unequal_counts_only_when_the_mode_expects_them(self):
        lines = [save(10), save(11), save(12), save(13), read(20), read(22),
                 "[CC: 30] Printer received end token\n"]
        # Default (baseline) still insists the two ports agree.
        with self.assertRaisesRegex(ValueError, "Save/read data counts differ"):
            membench.measure(lines)
        # A reducing mode declares the asymmetry up front, so it is accepted.
        ports = membench.measure(lines, {"save": 4, "read": 2})
        self.assertEqual((ports["save"]["count"], ports["read"]["count"]), (4, 2))
        # And a count that misses the declaration is still rejected.
        with self.assertRaisesRegex(ValueError, "Expected 3 read data flits, observed 2"):
            membench.measure(lines, {"save": 4, "read": 3})

    def test_retile_excludes_storage_limit_two_and_the_odd_single_tile_point(self):
        for mode in ("retile_l2b", "retile_b2l"):
            with self.subTest(mode=mode):
                spec = membench.MODES[mode]
                self.assertEqual(tuple(spec["limits"]), (20,))
                # cols_per_chunk = N / 2 must be whole, so N == 1 is not sweepable.
                self.assertNotIn(1, spec["sizes"])
                self.assertEqual(spec["sizes"][0], 2)

    def test_retile_input_hierarchy_matches_direction(self):
        self.assertEqual(membench.MODES["retile_l2b"]["shape"], [32, membench.TILES])
        self.assertEqual(membench.MODES["retile_b2l"]["shape"], [2, 2, 16, membench.HALF_TILES])

    def test_large_retile_geometry_fits_encoded_fields(self):
        for tiles, chunks, groups, rows in ((256, 2, 2, 16), (512, 4, 4, 8),
                                            (1024, 8, 8, 4)):
            geometry = membench.retile_geometry(tiles)
            self.assertEqual(geometry, {"n": chunks, "m": groups,
                                       "rows_per_mgroup": rows, "cols_per_chunk": 128})
            for mode in ("retile_l2b", "retile_b2l"):
                out = membench.parameterize(self.source, tiles, 20, mode)
                self.assertIn(f"n: {chunks}, m: {groups}", out)
                if tiles > 256:
                    self.assertIn("cols_per_chunk: 128", out)
                    if mode == "retile_b2l":
                        self.assertIn("tensor_shape: " + membench.shape_literal(
                            [groups, chunks, rows, 128]), out)
        self.assertEqual(membench.MODES["retile_b2l"]["shape"],
                         [2, 2, 16, membench.HALF_TILES])

    def test_issue_target_ports_match_the_closing_conditions(self):
        # (a) baseline both, (b) accumulation store, (c) repeat read, (d) retile both.
        self.assertEqual(membench.MODES["baseline"]["targets"], ("save", "read"))
        self.assertEqual(membench.MODES["accum_chunk"]["targets"], ("save",))
        self.assertEqual(membench.MODES["accum_group"]["targets"], ("save",))
        self.assertEqual(membench.MODES["repeat"]["targets"], ("read",))
        self.assertEqual(membench.MODES["passthrough"]["targets"], ("save", "read"))
        self.assertEqual(membench.MODES["retile_l2b"]["targets"], ("save", "read"))
        self.assertEqual(membench.MODES["retile_b2l"]["targets"], ("save", "read"))


if __name__ == "__main__":
    unittest.main()
