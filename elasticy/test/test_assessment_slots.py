"""The existing-mode and shuffle runners must share a three-simulation cap."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch

import run_throughput_sweep as runner


class SlotTests(unittest.TestCase):
    def test_four_workers_cannot_hold_more_than_three_slots(self):
        release = threading.Event()
        three_entered = threading.Event()
        lock = threading.Lock()
        active = maximum = 0

        def worker():
            nonlocal active, maximum
            with runner.simulation_slot(threading.Event()):
                with lock:
                    active += 1
                    maximum = max(maximum, active)
                    if active == 3:
                        three_entered.set()
                try:
                    self.assertTrue(release.wait(5))
                finally:
                    with lock:
                        active -= 1

        with tempfile.TemporaryDirectory() as directory, patch.object(runner, 'ROOT', Path(directory)):
            with ThreadPoolExecutor(max_workers=4) as pool:
                jobs = [pool.submit(worker) for _ in range(4)]
                try:
                    self.assertTrue(three_entered.wait(3))
                    with lock:
                        self.assertEqual(active, 3)
                finally:
                    release.set()
                for job in jobs:
                    job.result()
        self.assertEqual(maximum, 3)


if __name__ == '__main__':
    unittest.main()
