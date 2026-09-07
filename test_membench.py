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
        self.assertEqual(membench.measure(lines)["save"]["throughput"], 2.0)

    def test_filters_ports_and_control_but_includes_interchunk_gaps(self):
        lines = [save(1, port=1), save(2, xy=(2, 9)), save(3, payload="Tag_Ref 12"),
                 save(10), save(11), save(99, payload="Tag_EndToken"), save(110),
                 read(20), read(21), read(22, payload="Tag_EndToken"), read(120),
                 "[CC: 121] Printer received end token\n", read(130)]
        result = membench.measure(lines)
        self.assertEqual(result["save"], {"count": 3, "first_cycle": 10,
                         "last_cycle": 110, "throughput": 0.03})
        self.assertEqual(result["read"]["throughput"], 0.03)

    def test_rejects_incomplete_or_mismatched_logs(self):
        for lines in ([save(1), save(2), read(3), read(4)],
                      [save(1), save(2), read(3), "Printer received end token"]):
            with self.assertRaises(ValueError):
                membench.measure(lines)

    def test_single_cycle_span_is_undefined(self):
        with self.assertRaises(ValueError):
            membench.measure([save(1), read(3), "Printer received end token"])

    def test_threshold_boundaries(self):
        self.assertEqual([membench.point_color(x) for x in [0.89, 0.9, 0.989, 0.99, 1.1]],
                         ["red", "yellow", "yellow", "green", "green"])


class RunnerTests(unittest.TestCase):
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
            with self.assertRaisesRegex(ValueError, "Expected 32 data flits"):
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


if __name__ == "__main__":
    unittest.main()
