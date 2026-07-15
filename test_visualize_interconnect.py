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
