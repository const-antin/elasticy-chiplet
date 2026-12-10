"""Encoder reuse must preserve IDs, packed values and cache invalidation."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import configurations as encoder


def source(entries, helper=''):
    return ('package OperatorConfigs;\n'+helper+'\nmodule mkOperatorConfigs(Empty);\nrule emit;\n'
            + ''.join(f'Maybe#(Bit#(32)) cfg_{i} = tagged Valid {value};\n'
                      f'Bit#(16384) bits_{i} = zeroExtend(pack(cfg_{i}));\n'
                      f'$display("OPCONFIG {i} %h", bits_{i});\n' for i, value in entries)
            + '$finish(0);\nendrule\nendmodule\nendpackage\n')


class ConfigurationCache(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.calls = []
        self.revision = 'first'
        self.identity = patch.object(encoder, '_identity', side_effect=lambda s, p: (s, p, self.revision))
        self.compiler = patch.object(encoder, '_compile', side_effect=self.compile)
        self.identity.start(); self.compiler.start()
        self.addCleanup(self.identity.stop); self.addCleanup(self.compiler.stop)

    def compile(self, path, scalar_bits, pmu_sets):
        pairs = re.findall(r'cfg_(\d+) = tagged Valid (\d+);', path.read_text())
        self.calls.append(pairs)
        return '\n'.join(f'OPCONFIG {i} {int(v):04096x}' for i, v in pairs)

    def encode(self, entries, name='graph', scalar_bits=4, pmu_sets=128, helper=''):
        path = self.root/f'{name}.bsv'
        path.write_text(source(entries, helper))
        text = encoder.encode_graph(path, scalar_bits, pmu_sets, 2, cache_root=self.root/'cache')
        return {int(p[1]): int(p[2], 16) for line in text.splitlines() if (p := line.split())}

    def test_duplicates_and_renumbered_graph_reuse_exact_values(self):
        self.assertEqual(self.encode([(0, 7), (9, 7), (15, 12)]), {0: 7, 9: 7, 15: 12})
        self.assertEqual(sum(map(len, self.calls)), 2)
        self.assertEqual(self.encode([(31, 12), (6, 7)], name='another'), {31: 12, 6: 7})
        self.assertEqual(len(self.calls), 1)
        self.encode([(31, 12), (8, 14)], name='changed')
        self.assertEqual(self.calls[-1], [('0', '14')])

    def test_parameters_sources_and_helpers_invalidate_cache(self):
        self.encode([(0, 7)])
        self.encode([(0, 7)], scalar_bits=1)
        self.encode([(0, 7)], pmu_sets=4)
        self.revision = 'changed BSV/compiler'
        self.encode([(0, 7)])
        self.encode([(0, 7)], helper='// different helper definition')
        self.assertEqual(len(self.calls), 5)

    def test_corrupt_value_is_rebuilt(self):
        self.encode([(0, 7)])
        cached = next((self.root/'cache').glob('*/values/*.json'))
        cached.write_text(cached.read_text().replace('0007', '0008'))
        self.assertEqual(self.encode([(0, 7)]), {0: 7})
        self.assertEqual(len(self.calls), 2)

    def test_simultaneous_programs_share_one_batch_build(self):
        paths = [self.root/f'parallel-{i}.bsv' for i in range(2)]
        for path in paths: path.write_text(source([(0, 7)]))
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda p: encoder.encode_graph(p, 4, 128, 1, cache_root=self.root/'cache'), paths))
        self.assertEqual(results[0], results[1])
        self.assertEqual(len(self.calls), 1)

    def test_incomplete_encoder_output_is_not_cached(self):
        with patch.object(encoder, '_compile', return_value=''):
            with self.assertRaisesRegex(ValueError, 'omitted'):
                self.encode([(0, 7)])
        self.assertEqual(list((self.root/'cache').glob('*/values/*.json')), [])

    def test_dependent_or_duplicate_ids_are_rejected(self):
        with self.assertRaisesRegex(ValueError, 'duplicate'):
            encoder._split(source([(0, 7), (0, 8)]))
        with self.assertRaisesRegex(ValueError, 'independent'):
            encoder._split(source([(0, 7)]).replace('pack(cfg_0)', 'pack(cfg_1)'))


if __name__ == '__main__': unittest.main()
