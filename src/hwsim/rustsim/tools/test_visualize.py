#!/usr/bin/env python3
"""Smoke test for visualize.py: renders a small fixture (including a
deliberately truncated/partial trace -- the shape a manual kill mid-run
leaves behind) and checks the output HTML reflects it correctly.

Run with: python3 elasticy/tools/test_visualize.py
"""

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import visualize as V


def io_node(name, sid, coord, target_sid, target_ct, target_pid):
    return {
        "name": name, "sid": sid, "ct": "IO", "coord": coord,
        "order_index": 0, "ready": True,
        "targets": [[0, {"sid": {"id": target_sid, "compute_type": target_ct}, "pid": target_pid}]],
        "config": {"Io3Meta": {"io1": {"ArLinear": {"output_idx": 0}}, "mu1": None}},
    }


def cu_node(name, sid, coord):
    return {
        "name": name, "sid": sid, "ct": "CU", "coord": coord,
        "order_index": 0, "ready": False, "targets": [],
        "config": {"ComputeDirect": {"cu1": {"UnaryMap": {"opc": "Id"}}, "cu2": None, "mu1": None}},
    }


def data_event(cycle, to, sid, ct, pid, val, st, end):
    return {"cycle": cycle, "to": to,
            "msg": {"body": {"Data": [{"Scalar": val}, st, end, 0]},
                    "id": {"sid": {"id": sid, "compute_type": ct}, "pid": pid}, "thread": 0}}


class VisualizeTest(unittest.TestCase):
    def build_fixture(self):
        io_coord = {"x": 0, "y": 0}
        cu_coord = {"x": 1, "y": 0}
        dag = {"nodes": [
            io_node("source", 0, io_coord, 1, "CU", 0),
            cu_node("sink", 1, cu_coord),
        ]}
        # A complete stream (closes with end=1) to `sink`, plus a config
        # fragment and a still-open (pending) second element with no closing
        # end token -- exactly what a log looks like when cut mid-run.
        trace = [
            {"cycle": 1, "to": cu_coord, "msg": {"body": {"ConfigFragment": {"idx": 0, "total": 1, "payload": 0}},
                                                  "id": {"sid": {"id": 1, "compute_type": "CU"}, "pid": 0}, "thread": 0}},
            data_event(5, cu_coord, 1, "CU", 0, 42, 1, 1),
            data_event(6, cu_coord, 1, "CU", 0, 7, 0, 0),  # never closes -- partial/truncated
        ]
        return {"dag": dag, "trace": trace}, io_coord, cu_coord

    def test_render_from_dict_and_partial_trace_status(self):
        log, io_coord, cu_coord = self.build_fixture()
        node_map, edges = V.build_graph(log["dag"])
        self.assertEqual(len(node_map), 2)
        self.assertEqual(len(edges), 1)

        summary = V.summarize(node_map, log["trace"])
        cu_key = V.coord_key(cu_coord)
        self.assertIn(cu_key, summary)
        # One pid closed (terminated shape), the other still open -- overall
        # status must reflect the still-open one, not silently show terminated.
        self.assertEqual(summary[cu_key]["status"], "pending")

        io_key = V.coord_key(io_coord)
        self.assertEqual(summary[io_key]["status"], "idle", "source never received anything back")

    def test_render_html_writes_file_with_expected_content(self):
        log, io_coord, cu_coord = self.build_fixture()
        node_map, edges = V.build_graph(log["dag"])
        summary = V.summarize(node_map, log["trace"])
        html = V.generate_html(node_map, edges, summary)

        self.assertIn("dagre", html)
        self.assertIn('"status": "pending"', html)
        self.assertIn("Recent deliveries", html)

        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "out.html")
            with open(path, "w") as f:
                f.write(html)
            self.assertTrue(os.path.getsize(path) > 0)

    def test_reconstruct_shape_on_simple_run(self):
        # Two complete 2-element rows (stop token 1 closes each row).
        shape, n_complete, pending = V.reconstruct_shape([0, 1, 0, 1])
        self.assertEqual(shape, [2])
        self.assertEqual(n_complete, 2)
        self.assertEqual(pending, 0)

    def test_reconstruct_shape_on_truncated_run_reports_pending(self):
        # A row started but never closed (no stop token at all yet).
        shape, n_complete, pending = V.reconstruct_shape([0])
        self.assertEqual(pending, 1)


if __name__ == "__main__":
    unittest.main()
