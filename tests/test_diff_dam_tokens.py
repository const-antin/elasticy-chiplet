"""Parity must fail closed on missing/truncated logs, regardless of prefixes."""
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location("diff_dam_tokens", Path(__file__).parents[1] / "scripts" / "diff_dam_tokens.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def compare(monkeypatch, a, b):
    monkeypatch.setattr(mod, "load", lambda path: a if path == "a" else b)
    return mod.main(["diff", "a", "b"])


def test_exact_sequences_ignore_cycles(monkeypatch):
    assert compare(monkeypatch, {"channel": [(1, "tile", 0, 1)]}, {"channel": [(9, "tile", 0, 1)]}) == 0


def test_truncated_suffix(monkeypatch):
    assert compare(monkeypatch, {"channel": [(1, "tile", 0, 1), (2, "tile", 1, 1)]}, {"channel": [(9, "tile", 0, 1)]}) == 1


def test_different_channel_sets_same_count(monkeypatch):
    assert compare(monkeypatch, {"a": [(1, "tile", 0, 1)]}, {"b": [(9, "tile", 0, 1)]}) == 1


def test_empty_logs(monkeypatch):
    assert compare(monkeypatch, {}, {}) == 2


def test_payload_independent_token_mismatch(monkeypatch):
    # Full channel key shape is used by the mismatch diagnostic.
    key = ("out", 0, (0, 0), (1, 0), 1, "IO", 0)
    assert compare(monkeypatch, {key: [(1, "tile", 0, 1)]}, {key: [(9, "tile", 1, 1)]}) == 1


def test_missing_end_token_is_truncation(tmp_path):
    a, b = tmp_path / "a", tmp_path / "b"
    a.mkdir()
    b.mkdir()
    prefix = "[CC: 1] VC Interconnect -> CU [Port 0] (0, 0) to (1, 0): Flit: ChannelMessage { body: "
    suffix = ", id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 1 } }\n"
    tile = prefix + "tagged Tag_Data <tagged Tag_Tile 'h01, 0, 1>" + suffix
    end = prefix.replace("CC: 1", "CC: 2") + "tagged Tag_EndToken " + suffix
    (a / "chip_0.log").write_text(tile + end)
    (b / "chip_0.log").write_text(tile)
    assert mod.main(["diff", str(a), str(b)]) == 1
    (b / "chip_0.log").write_text(tile + end)
    assert mod.main(["diff", str(a), str(b)]) == 0
