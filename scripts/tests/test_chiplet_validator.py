import importlib.util
import pytest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location("chiplet_validator",
    Path(__file__).resolve().parents[2] / "hardware/res/validate_program.py")
validator = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(validator)


def test_hardware_geometry_uses_actual_chiplet_build_definitions():
    assert validator.hardware_geometry("-D CHIPLET_SYSTEM") == (1, 2, 2, True)
    assert validator.hardware_geometry("-D CHIPLET_SYSTEM -D CHIPLET_GRID_N=2 -D CHIPLET_GRID_X=3") == (2, 3, 2, True)
    assert validator.hardware_geometry("") == (4, 1, 1, False)


def test_target_at_one_location_does_not_feed_same_sid_elsewhere():
    configs = []
    for name, xy in [("sink_a", (2, 1)), ("sink_b", (5, 1))]:
        configs.append(dict(name=name, tag="PMU_3META_COMPUTE", line=1,
            stream_id=0, compute_type="PMU", placement=xy,
            body="pmu1: tagged Invalid, mu1: tagged Valid (tagged Tag_Printer "
                 "PrinterConfig { input_idx: 0 }), mu2: tagged Invalid, "
                 "mu3: tagged Invalid, cu1: tagged Invalid"))
    text = ("tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, "
            "compute_type:ComputeType_PMU }, pid: 0 }, "
            "location: Location{ x: fromInteger(2), y: fromInteger(1) } }")
    errors = validator.check_unit_inputs(configs, text)
    assert len(errors) == 1
    assert "sink_b" in errors[0]


def test_larger_chiplet_coordinates():
    assert validator.hardware_geometry('-D CHIPLET_SYSTEM -D CHIPLET_GRID_N=4 -D CHIPLET_GRID_X=8 -D CHIPLET_GRID_Y=8') == (4, 8, 8, True)
    with pytest.raises(ValueError, match='coordinate overflow'):
        validator.hardware_geometry('-D CHIPLET_SYSTEM -D CHIPLET_GRID_N=8 -D CHIPLET_GRID_X=8 -D CHIPLET_GRID_Y=8')
