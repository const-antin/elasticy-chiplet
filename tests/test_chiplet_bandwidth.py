"""The hex layout must preserve chip/side/direction independence."""
import importlib.util
from pathlib import Path
import sys

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "chiplet_bandwidth.py"


def module():
    assert SCRIPT.exists(), "runtime chiplet bandwidth encoder is missing"
    spec = importlib.util.spec_from_file_location("chiplet_bandwidth", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    return mod


def test_directional_override_changes_only_its_three_words():
    bw = module()
    words = bw.encode_bandwidth(2, 2, credits=1, period=4,
        overrides={(1, 0, "east", "egress"): (2, 1, False)})
    values = [int(line, 16) for line in words.splitlines()]
    assert len(values) == 96
    # Chip1 east egress: (1*8 + 1*2 + 1)*3 = 33.
    assert values[33:36] == [2, 1, 0]
    assert values[:33] == [1, 4, 0] * 11
    assert values[36:] == [1, 4, 0] * 20


def test_bypass_and_zero_bandwidth_are_distinct():
    bw = module()
    assert bw.encode_bandwidth(1, 1, credits=0, period=1).splitlines() == [
        "00000000", "00000001", "00000000"] * 8
    assert bw.encode_bandwidth(1, 1, credits=0, period=1, bypass=True).splitlines() == [
        "00000000", "00000001", "00000001"] * 8


@pytest.mark.parametrize("kwargs", [dict(grid_x=0), dict(grid_y=-1),
    dict(credits=-1), dict(credits=2**32), dict(period=0), dict(period=2**32),
    dict(overrides={(2, 0, "east", "egress"): (1, 1, False)}),
    dict(overrides={(0, 0, "up", "egress"): (1, 1, False)}),
    dict(overrides={(0, 0, "north", "egress"): (1, 0, False)})])
def test_invalid_settings_rejected(kwargs):
    bw = module()
    settings = dict(grid_x=2, grid_y=2, credits=1, period=1)
    settings.update(kwargs)
    with pytest.raises(ValueError):
        bw.encode_bandwidth(**settings)
