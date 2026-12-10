"""The fabric shuffle oracle must reject corruption, metadata and round loss."""
import re
from pathlib import Path
import shutil
import tempfile
import unittest
from run_dam_shuffle import validate, program, bench, fixture_overlay, ROOT


class DAMShuffleTests(unittest.TestCase):
    def setUp(self):
        bench.SAVE = re.compile(r'SAVE')
        self.expected = [7 | (1 << 128) | (2 << 132), 9 | (3 << 128) | (4 << 132)]
        self.log = '\n'.join(
            f'[CC: {100*r+10+i}] SAVE sid: StreamID {{id: {r}}}, pid: 0 Tag_Data < Tag_Tile >' for r in (0, 1) for i in (0, 1))
        self.log += '\n' + '\n'.join(
            f'[CC: {100*r+20+i}] SHUFFLE_OBS stage=1 sid={r} payload={p:x} st={st} tst={tst}'
            for r in (0, 1) for i, (p, st, tst) in enumerate(((7, 1, 2), (9, 3, 4))))
        self.log += '\n' + 'Printer received end token\n' * 4

    def test_two_round_windows_include_handoff_gap(self):
        result = validate(self.log, self.expected, 2)
        self.assertEqual(result['outputs'], 4)
        self.assertAlmostEqual(result['copies_per_store_cycle'], 4 / 101)
        self.assertEqual(result['first_round_copies_per_store_cycle'], 2)

    def test_corruption_and_each_stop_field_are_rejected(self):
        for original, changed in (('payload=7', 'payload=8'), ('st=1 ', 'st=0 '), ('tst=2', 'tst=3')):
            with self.subTest(field=original), self.assertRaisesRegex(ValueError, 'mismatch'):
                validate(self.log.replace(original, changed, 1), self.expected, 2)

    def test_missing_round_and_input_are_rejected(self):
        with self.assertRaisesRegex(ValueError, 'two completed'):
            validate(self.log.replace('Printer received end token', '', 1), self.expected, 2)
        with self.assertRaisesRegex(ValueError, 'input tiles'):
            validate(self.log.replace('SAVE', 'OTHER', 1), self.expected, 2)

    def test_real_fabric_configs_have_two_independent_inputs_and_rounds(self):
        source = program(32, 4, 2, 4)
        self.assertEqual(source.count('encoder.writeInstruction'), 6)
        self.assertEqual(source.count('Tag_Shuffle ShuffleConfig'), 2)
        self.assertIn('rank: 4, logical_rank: 2, index_offset: 0', source)
        self.assertIn('placement: tagged Valid Location {x: 4, y: 8}', source)
        self.assertNotIn('placement: tagged Valid Location {x: 4, y: 9}', source)

    def test_index_offset_reaches_the_fabric_config(self):
        self.assertIn('logical_rank: 2, index_offset: 128',
                      program(32, 4, 2, 4, offset=128))

    def test_fixture_overlay_only_changes_source_and_sink(self):
        names = ['src/SCU/elements/ReconfigurableIOUnit.bsv', 'src/SCU/Operators/UnifiedMeta.bsv']
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in names:
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(ROOT / name, root / name)
            patch = fixture_overlay(root)
            self.assertEqual(re.findall(r'^--- (.+)$', patch, re.M), names)
            self.assertNotIn('BSV_PMU.bsv', patch)


if __name__ == '__main__':
    unittest.main()
