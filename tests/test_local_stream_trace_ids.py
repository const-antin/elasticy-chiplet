"""Location-local IDs must not merge unrelated hardware trace streams."""
import importlib.util
import json
from pathlib import Path
import sys

SPEC = importlib.util.spec_from_file_location("correlate_traces",
    Path(__file__).resolve().parents[1] / "scripts" / "correlate_traces.py")
correlate = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = correlate
SPEC.loader.exec_module(correlate)


def test_same_local_id_at_two_locations_keeps_distinct_trace_buckets(tmp_path):
    trace = tmp_path / "trace.log"
    trace.write_text("\n".join(
        f"[CC: 4] VC Interconnect -> CU [Port 0] (0, 0) to ({x}, 1): "
        f"Flit: ChannelMessage {{ body: tagged Tag_Data <tagged Tag_Tile 'h1, {st},'h0, {st}>, "
        "id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MMU }, pid: 0 } }"
        for x, st in [(1, 1), (4, 2)]))
    buckets, enabled = correlate.load_bluesim_trace(str(trace))
    assert enabled
    assert len(buckets) == 2
    assert buckets[(0, "ComputeType_MMU", 0, 1, 1)]["st"] == [1]
    assert buckets[(0, "ComputeType_MMU", 0, 4, 1)]["st"] == [2]


def test_channel_map_uses_location_with_local_id(tmp_path):
    channel_map = tmp_path / "map.json"
    channel_map.write_text(json.dumps({"edges": [
        dict(dst_sid=0, dst_ct="ComputeType_MMU", dst_pid=0, dst_x=1, dst_y=1, corr_key="7:0"),
        dict(dst_sid=0, dst_ct="ComputeType_MMU", dst_pid=0, dst_x=4, dst_y=1, corr_key="8:0"),
    ]}))
    mapped = correlate.load_channel_map(str(channel_map))
    assert mapped[(0, "ComputeType_MMU", 0, 1, 1)] == ["7:0"]
    assert mapped[(0, "ComputeType_MMU", 0, 4, 1)] == ["8:0"]
