import importlib.util
from pathlib import Path
import unittest
import os
import tempfile
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('portable_pmu_native', HERE/'run_native.py')
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


def log(name):
    return (HERE/'evidence'/name).read_text()


class NativeEvidenceTests(unittest.TestCase):
    def test_discovered_tools_preserve_cpp_driver_symlink_and_bsc_path(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary)
            for name in ('clang', 'bsc'):
                (binary/name).write_text('#!/bin/sh\nexit 0\n')
                (binary/name).chmod(0o755)
            (binary/'clang++').symlink_to(binary/'clang')
            with patch.dict(os.environ, PATH=str(binary)):
                tools = runner.tool_paths('bsc', 'clang++')
            self.assertEqual(tools.get('cxx'), str(binary/'clang++'))
            self.assertEqual(tools.get('bsc'), str(binary/'bsc'))
            self.assertEqual(tools.get('path_prefix'), str(binary))

    def test_pending_red_requires_native_failure_marker_not_exit_status(self):
        self.assertEqual(runner.check_pending(log('pending-red.log'), 'red').get('status'), 'RED')

    def test_pending_green_has_actual_physical_read_after_delayed_close(self):
        result = runner.check_pending(log('pending-green.log'), 'green')
        self.assertEqual(result.get('status'), 'PASS')
        self.assertEqual(result.get('physical_reads'), 74)

    def test_lease_setup_failure_is_never_behavioral_red(self):
        with self.assertRaises(ValueError):
            runner.check_pending('FAIL lease denied\n', 'red')

    def test_pending_red_without_physical_transactions_is_rejected(self):
        text = '\n'.join(x for x in log('pending-red.log').splitlines()
                         if not x.startswith('OFFCHIP_TRANSACTIONS '))
        with self.assertRaises(ValueError):
            runner.check_pending(text, 'red')

    def test_original_migration_failure_has_copy_before_onchip_patch_at_flip(self):
        result = runner.check_migration(log('migration-red.log'), 'red')
        self.assertEqual(result.get('status'), 'RED')
        self.assertEqual(result.get('copy_time'), 25900)
        self.assertEqual(result.get('apply_time'), 25910)
        self.assertEqual(result.get('flip_time'), 25910)
        self.assertEqual(result.get('mapping_kind'), 0)

    def test_combined_migration_patch_is_held_until_map_visible_offchip(self):
        result = runner.check_migration(log('migration-green.log'), 'green')
        self.assertEqual(result.get('status'), 'PASS')
        self.assertEqual(result.get('apply_time'), 25920)
        self.assertEqual(result.get('mapping_kind'), 1)
        self.assertEqual(result.get('physical_reads'), 1)

    def test_late_patch_control_does_not_claim_race_coverage(self):
        result = runner.check_migration(log('migration-late-control.log'), 'green', require_hold=False)
        self.assertEqual(result.get('status'), 'PASS')
        self.assertEqual(result.get('apply_time'), 26030)

    def test_calibration_measures_stimulus_cycle_from_real_events(self):
        result = runner.plan_migration(log('migration-calibration.log'), log('migration-red-late-control.log'))
        self.assertEqual(result.get('target_cycle'), 2588)
        self.assertEqual(result.get('late_cycle'), 2600)
        self.assertEqual(result.get('period'), 10)

    def test_copy_only_calibration_cannot_be_a_migration_green(self):
        with self.assertRaises(ValueError):
            runner.check_migration(log('migration-calibration.log'), 'green')


if __name__ == '__main__':
    unittest.main()
