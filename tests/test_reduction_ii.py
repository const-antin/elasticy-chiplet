"""Trace checks for the static fixtures in benchmark_reductions.py."""
import pytest

from scripts.reduction_ii import measure_intervals, require_flash_ii_one


def io(x, write=False):
    mode = "Write {input_idx: 0}" if write else "Read {output_idx: 0}"
    return ("ReconfigurableIO_3META_Config { direction: tagged " + mode
            + ", scalar_metadata: False, placement: tagged Valid Location{ "
            + f"x: fromInteger({x}), y: fromInteger(0)" + " } };")


def tile(cc, x, write=False, port=0, y=0):
    route = (f"VC Interconnect -> CU [Port {port}] (0, 0) to ({x}, {y})" if write else
             f"CU -> VC Interconnect [Port {port}] ({x}, 0) to (0, 0)")
    return (f"[CC: {cc}] {route}: Flit: ChannelMessage "
            "{ body: tagged Tag_Data <tagged Tag_Tile 'h0> }")


def test_two_inputs_injection_and_final_output_are_independent():
    cfg = io(1) + io(2) + io(3, True)
    log = [tile(t, 1) for t in (1, 2, 20, 21, 29, 30, 42, 43)]
    log += [tile(t, 2) for t in (3, 4, 17, 18, 31, 32, 40, 41)]
    log += [tile(t, 3, True) for t in (12, 44, 58, 70)]
    log += [tile(22, 3, True, port=1), tile(25, 1).replace("Tag_Data", "Tag_Request")]
    result = measure_intervals(cfg, log, "flash", 4, 2, 2, 4)
    assert result["input_cycles"]["timestamps"] == [3, 20, 31, 42]
    assert result["input_cycles"]["mean"] == 11
    assert result["output_cycles"] == dict(minimum=12, maximum=14, mean=13,
                                           timestamps=[12, 44, 58, 70])


def test_scan_uses_the_last_prefix_of_each_invocation():
    cfg = io(1) + io(2, True)
    log = [tile(t, 1) for t in (1, 2, 4, 5)]
    log += [tile(t, 2, True) for t in (2, 5, 6, 8)]
    assert measure_intervals(cfg, log, "scan", 2, 2, 1, 2)["output_cycles"]["mean"] == 3
    with pytest.raises(ValueError, match="expected 4 data tiles"):
        measure_intervals(cfg, log[:-1], "scan", 2, 2, 1, 2)


@pytest.mark.parametrize("case, first, last", [("masked", 1, 2), ("sum", 2, 2), ("sum", 1, 3)])
def test_invalid_interval(case, first, last):
    with pytest.raises(ValueError, match="static case"):
        measure_intervals("", [], case, 2, 1, first, last)


@pytest.mark.parametrize("case", ["flash", "flash-tuple", "flash-scan"])
def test_local_loop_rate_skips_merge_and_invocation_boundaries(case):
    def loop(x, contexts, trips):
        return ("tagged Tag_Select SelectConfig { feedback_input_idx: 1, "
                + f"trip_count: {trips}, num_contexts: {contexts}" + " }, placement: tagged Valid Location{ "
                + f"x: fromInteger({x}), y: fromInteger(0)" + " }, order_index: 0")

    cfg = io(1) + io(2) + io(3, True) + "order_index: 0"
    cfg += "".join(loop(x, 4, 2) for x in (4, 5, 6))
    cfg += "".join(loop(x, 1, 4) for x in (7, 8, 9))
    log = []
    for i, stride in enumerate((5, 2, 4)):
        start = i * 100
        for j in range(8):
            for x in (1, 2):
                log.append(tile(start + j, x))
            for x in (4, 5, 6):
                log.append(tile(start + stride * j, x, True, 1))
        for j in range(4):
            for x in (7, 8, 9):
                log.append(tile(start + 40 + 5 * j, x, True, 1))
        log.append(tile(start + 60, 3, True))
    result = measure_intervals(cfg, log, case, 3, 8, 1, 3, chunks=4)
    assert result["output_cycles_per_step"] == 12.5
    assert len(result["combine_cycles_per_partial"]) == 3
    assert all(rate["mean"] == 5 for rate in result["combine_cycles_per_partial"].values())
    with pytest.raises(ValueError, match="expected 12 data tiles, saw 11"):
        measure_intervals(cfg, log[:-2] + log[-1:], case, 3, 8, 1, 3, chunks=4)
    assert result["input_cycles_per_step"]["mean"] == 1
    assert result["output_cycles"]["mean"] == 100
    assert len(result["feedback_cycles_per_step"]) == 3
    for loop_rate in result["feedback_cycles_per_step"].values():
        assert loop_rate == dict(mean=2, per_invocation=[5, 2, 4])


def test_data_link_bound_counts_shared_xy_hops_once_per_injection():
    cfg = io(1) + io(2, True)
    log = [tile(t, 1) for t in (1, 2, 4, 5)] + [tile(t, 2, True) for t in (3, 6)]
    for x, y in ((2, 0), (2, 1), (3, 1)):
        log += [tile(t, 1, port=3).replace("to (0, 0)", f"to ({x}, {y})")
                for t in (1, 2, 4, 5)]
    stats = measure_intervals(cfg, log, "sum", 2, 2, 1, 2)
    assert stats["busiest_xy_link"] == dict(source=[1, 0], destination=[2, 0],
                                           data_flits=12, flits_per_step=3)


def test_tuple_reads_require_every_field():
    cfg = "".join(io(x) for x in range(1, 5)) + io(5, True)
    log = [tile(t + x, x) for t in (0, 7) for x in range(1, 5)]
    log.extend([tile(6, 5, True), tile(13, 5, True)])
    result = measure_intervals(cfg, log, "sum+max+max+sum", 2, 1, 1, 2)
    assert result["input_cycles"]["timestamps"] == [4, 11]
    with pytest.raises(ValueError, match="Unexpected tensor ports"):
        measure_intervals(cfg, log, "sum+max", 2, 1, 1, 2)


def test_scan_feedback_distinguishes_shared_group_ports_and_serial_merge():
    def select(port, trips):
        return ("tagged Tag_Select SelectConfig { "
                f"trip_count: {trips}, feedback_input_idx: {port}, num_contexts: 1 }}")

    def location(x):
        return f"placement: tagged Valid Location{{ x: fromInteger({x}), y: fromInteger(1) }}, order_index: 0"

    config = (io(1) + io(2) + io(3, True) + "order_index: 0"
              + select(0, 4) + select(1, 4) + location(2) + select(0, 4) + location(3)
              + select(0, 1) + select(1, 1) + select(2, 1) + location(4))
    log = []
    for t in range(8):
        log.extend([tile(t, 1), tile(t, 2)])
        for x, port in [(2, 0), (2, 1), (3, 0)]:
            log.append(tile(t, x, True, port, 1))
    log.extend([tile(9, 3, True), tile(13, 3, True)])
    for t in (8, 12):
        log.extend(tile(t, 4, True, p, 1) for p in range(3))
    result = measure_intervals(config, log, "flash-scan", 2, 4, 1, 2, chunks=1)
    assert set(result["feedback_cycles_per_step"]) == {
        "(2,1) port 0", "(2,1) port 1", "(3,1) port 0",
    }
    with pytest.raises(ValueError, match="expected 2 data tiles, saw 1"):
        measure_intervals(config, log[:-1], "flash-scan", 2, 4, 1, 2, chunks=1)


def test_full_rate_requires_each_output_gap_and_each_local_loop():
    rates = {i: {"per_invocation": [2, 1, 1, 1]} for i in range(3)}
    ii = dict(first=2, last=4, intervals=2, feedback_cycles_per_step=rates,
              output_cycles=dict(minimum=1024, maximum=1024))
    require_flash_ii_one(ii, 1024)
    rates[2]["per_invocation"][2] = 1.01
    with pytest.raises(ValueError, match="local II"):
        require_flash_ii_one(ii, 1024)
    rates[2]["per_invocation"][2] = 1
    ii["output_cycles"].update(minimum=1023, maximum=1025)
    with pytest.raises(ValueError, match="cycles/output"):
        require_flash_ii_one(ii, 1024)
