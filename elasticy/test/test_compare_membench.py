"""Protect the archived-PDF comparison against stale or mismatched evidence."""
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from compare_membench import compare, load_pdf_reference


class ComparisonTests(unittest.TestCase):
    def test_one_cycle_regression_is_visible(self):
        key = ("baseline", 2, 32, "save")
        old = {key: dict(count=1024, first_cycle=10, last_cycle=1034)}
        new = {key: dict(count=1024, first_cycle=100, last_cycle=1125)}
        row, = compare(old, new)
        self.assertTrue(row["regression"])
        self.assertEqual(row["extra_cycles"], 1)

    def test_count_mismatch_is_not_a_performance_result(self):
        with self.assertRaisesRegex(ValueError, "flit count"):
            compare({1: dict(count=32)}, {1: dict(count=31)})

    def test_missing_case_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "points do not match"):
            compare({1: {}}, {})

    def test_pdf_precedence_and_hash_validation(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            assessment = root / "membench_results/gh18/throughput-assessment"
            assessment.mkdir(parents=True)
            hashes = {}
            paths = []
            for layer, span in (
                ("bounded-validation/shared-input-fix/full-sweep", 100),
                ("short-profile/cleanup/attempt2/short-sweep/full", 90),
            ):
                path = assessment.parent / layer / "storage_limit_2/results.json"
                path.parent.mkdir(parents=True)
                timing = dict(count=32, first_cycle=10, last_cycle=10 + span)
                point = dict(tiles=1, save=timing, read=timing,
                             payload_correctness=dict(status="passed"))
                path.write_text(json.dumps(dict(system="full", mode="baseline",
                                                storage_limit=2, points=[point])))
                hashes[str(path.relative_to(root))] = hashlib.sha256(path.read_bytes()).hexdigest()
                paths.append(path)
            (assessment / "graph-inputs.json").write_text(json.dumps(dict(input_sha256=hashes)))
            points, sources = load_pdf_reference(assessment)
            key = ("baseline", 2, 1, "save")
            self.assertEqual(points[key]["last_cycle"], 100)
            self.assertEqual(sources[key], str(paths[-1].relative_to(root)))
            paths[-1].write_text(paths[-1].read_text() + "\n")
            with self.assertRaisesRegex(ValueError, "hash mismatch"):
                load_pdf_reference(assessment)


if __name__ == "__main__":
    unittest.main()
