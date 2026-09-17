"""A failed simulator result must fail the integrated flow."""

import json

import pytest
import step_perf

from scripts.build_and_simulate import simulate_program


def test_failed_simulation_preserves_evidence_and_raises(tmp_path, monkeypatch):
    step = tmp_path / "step"
    step.mkdir()
    graph = step / "failed.pb"
    graph.write_bytes(b"")
    monkeypatch.setattr(step_perf, "run_graph", lambda *args: (False, 17, 2, 0))
    with pytest.raises(RuntimeError, match="step_perf simulation failed"):
        simulate_program(graph, tmp_path)
    evidence = json.loads((step / "golden.json").read_text())
    assert evidence["result"] is False and evidence["cycles"] == 17
