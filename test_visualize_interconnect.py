#!/usr/bin/env python3
"""Tests for BSV config decoding in visualize_interconnect.py.

Run: python3 elasticy/test_visualize_interconnect.py
(No pytest dependency — plain asserts so it runs anywhere.)
"""
import importlib.util
import os

_HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location(
    "viz_ic", os.path.join(_HERE, "visualize_interconnect.py"))
viz = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(viz)


def test_decode_vec_from_list_pad():
    v = viz.decode_bsv_value("vecFromListPad(Cons(2, Cons(1, Cons(2, Cons(8, Nil)))), 0)")
    assert v == [2, 1, 2, 8], v


def test_decode_tagged_valid_and_invalid():
    assert viz.decode_bsv_value("tagged Valid 3") == 3
    assert viz.decode_bsv_value("tagged Invalid") is None


def test_decode_bool_and_int():
    assert viz.decode_bsv_value("True") is True
    assert viz.decode_bsv_value("False") is False
    assert viz.decode_bsv_value("25") == 25


def test_decode_unknown_falls_back_to_raw_string():
    # An unrecognized construct must not throw; it returns its trimmed source.
    out = viz.decode_bsv_value("SomeFutureThing<weird, 0x1>")
    assert out == "SomeFutureThing<weird, 0x1>", out


def test_parse_struct_fields_respects_nesting():
    body = ("count: 4, shape: vecFromListPad(Cons(2, Cons(8, Nil)), 0), "
            "transposed: False")
    fields = viz.parse_struct_fields(body)
    assert fields["count"] == 4, fields
    assert fields["shape"] == [2, 8], fields
    assert fields["transposed"] is False, fields


# A trimmed but realistic PackedConfigs.bsv snippet covering the named ops.
_BSV_SNIPPET = """
package PackedConfigs;
ReconfigurablePMU_3META_Config config_0 = ReconfigurablePMU_3META_Config {
    mu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig{ input_idx: 0, rank: 2 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticCfg{ input_idx: 1, count: 4 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Nil), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) }
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(2, Cons(1, Cons(2, Cons(8, Nil)))), 0), transposed: False, file_path_id: 25 }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Nil), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(0) }
 };
endpackage
"""


def _write_snippet(tmp):
    p = os.path.join(tmp, "PackedConfigs.bsv")
    with open(p, "w") as f:
        f.write(_BSV_SNIPPET)
    return p


def test_parse_bsv_configs_captures_per_slot_configs():
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        path = _write_snippet(tmp)
        configs = viz.parse_bsv_configs(path)
    by_sid = {(c["sid"], c["ct"]): c for c in configs}

    pmu = by_sid[(7, "ComputeType_PMU")]
    slots = {c["slot"]: c for c in pmu["configs"]}
    assert slots["mu1"]["tag"] == "Bufferize", slots["mu1"]
    assert slots["mu1"]["fields"]["rank"] == 2, slots["mu1"]
    assert slots["mu2"]["tag"] == "RepeatStatic", slots["mu2"]
    assert slots["mu2"]["fields"]["count"] == 4, slots["mu2"]
    # Invalid slots carry no config block.
    assert "mu3" not in slots, slots

    io = by_sid[(1, "ComputeType_IO")]
    io_slots = {c["slot"]: c for c in io["configs"]}
    arl = io_slots["io1"]
    assert arl["tag"] == "AR_Linear", arl
    assert arl["fields"]["tensor_shape"] == [2, 1, 2, 8], arl
    assert arl["fields"]["file_path_id"] == 25, arl
    assert arl["fields"]["transposed"] is False, arl


def test_dam_locations_keep_reused_stream_ids_separate():
    configs = [dict(sid=0, ct="ComputeType_IO", coord=[x, 0], targets=[])
               for x in (0, 6)]
    nodes, edges = viz.build_dag(configs)
    assert len(nodes) == 2, nodes


def test_dam_directory_sorts_workers_and_keeps_transfer_coordinates():
    import tempfile
    from pathlib import Path
    def line(cycle, direction, x):
        return (f"[CC: {cycle}] {direction} [Port 0] (0, 0) to ({x}, 0): "
                "Flit: ChannelMessage { body: tagged Tag_EndToken, "
                "id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 } }\n")
    with tempfile.TemporaryDirectory() as directory:
        p = Path(directory)
        (p / "chip_0.log").write_text(line(4, "CU -> VC Interconnect", 6))
        (p / "chip_1.log").write_text(line(7, "VC Interconnect -> CU", 6))
        records = viz.parse_trace(p)
    assert [r["cycle"] for r in records] == [4, 7], records
    assert [r["direction"] for r in records] == ["send", "receive"], records
    assert records[1]["src_coord"] == [0, 0]
    assert records[1]["dst_coord"] == [6, 0]


def test_target_coordinates_and_unseen_inputs_are_preserved():
    import tempfile
    from pathlib import Path
    text = _BSV_SNIPPET.replace(
        "targets: vecFromListPad(Cons(tagged Invalid, Nil), tagged Invalid)",
        "targets: vecFromListPad(Cons(tagged Valid TargetLoc { gpid: GlobalPortID { "
        "sid: StreamID { id: 1, compute_type: ComputeType_IO }, pid: 1 }, "
        "location: Location { x: fromInteger(7), y: fromInteger(0) } }, Nil), tagged Invalid)", 1)
    with tempfile.TemporaryDirectory() as directory:
        p = Path(directory) / "PackedConfigs.bsv"
        p.write_text(text)
        configs = viz.parse_bsv_configs(p)
    assert configs[0]["targets"][0]["dst_coord"] == [7, 0]
    nodes, edges = viz.build_dag(configs)
    trace = [dict(cycle=9, sid=1, ct="ComputeType_IO", pid=0, kind="end",
                  direction="receive", src_coord=[3, 4], dst_coord=[7, 0])]
    summary = viz.merge(nodes, trace, edges)
    assert not summary[edges[0]["dst"]]["terminated"]  # port 1 never received End


def test_edge_counts_distinguish_senders_and_do_not_double_count_transfers():
    nodes = {"a": {"coord": [0, 0]}, "b": {"coord": [6, 0]}}
    dst = viz.node_key(0, "ComputeType_IO", [12, 0])
    edges = [dict(src=src, dst=dst, out_pid=0, dst_pid=1) for src in ("a", "b")]
    base = dict(sid=0, ct="ComputeType_IO", pid=1, kind="end",
                src_coord=[0, 0], dst_coord=[12, 0])
    trace = [dict(base, cycle=2, direction="send"), dict(base, cycle=8, direction="receive")]
    activity = viz.edge_activity(nodes, edges, trace)
    assert (activity[0]["sent"], activity[0]["flits"], activity[0]["end_received"]) == (1, 1, 1)
    assert activity[0]["last_cycle"] == 8
    assert activity[1]["sent"] == activity[1]["flits"] == 0


def test_source_completion_uses_output_end_instead_of_marking_it_idle():
    source = viz.node_key(0, "ComputeType_IO", [0, 0])
    sink = viz.node_key(0, "ComputeType_IO", [6, 0])
    nodes = {source: {"coord": [0, 0]}, sink: {"coord": [6, 0]}}
    edges = [dict(src=source, dst=sink, out_pid=1, dst_pid=0)]
    trace = [dict(cycle=3, sid=0, ct="ComputeType_IO", pid=0, kind="end",
                  direction="send", src_coord=[0, 0], dst_coord=[6, 0])]
    summary = viz.merge(nodes, trace, edges)
    assert summary[source]["terminated"]
    assert not summary[sink]["terminated"]


def _run_all():
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    failed = 0
    for t in tests:
        try:
            t()
            print(f"PASS {t.__name__}")
        except Exception as e:  # noqa: BLE001
            failed += 1
            print(f"FAIL {t.__name__}: {type(e).__name__}: {e}")
    print(f"\n{len(tests) - failed}/{len(tests)} passed")
    return failed


if __name__ == "__main__":
    import sys
    sys.exit(1 if _run_all() else 0)
