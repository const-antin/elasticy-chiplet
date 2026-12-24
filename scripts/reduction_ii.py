"""Measure invocation spacing at the tensor I/O ports of the static reduction fixtures."""
import re
from collections import Counter
from itertools import pairwise
from statistics import mean

# VCInterconnect logs injection at handle_input and delivery at do_ack.
_TILE = re.compile(
    r"\[CC:\s*(\d+)\] (CU -> VC Interconnect|VC Interconnect -> CU) "
    r"\[Port\s+(\d+)\] \((\d+), (\d+)\) to \((\d+), (\d+)\): "
    r"Flit: ChannelMessage \{ body: tagged Tag_Data <tagged Tag_Tile\b"
)


def _tensor_ports(config):
    """Use placement AND port because an I/O group can also host feedback."""
    ports = {}
    for block in config.split("ReconfigurableIO_3META_Config {")[1:]:
        block = block.partition("};")[0]
        if "scalar_metadata: False" not in block:
            continue
        io = re.search(r"direction: tagged (Read|Write) \{\w+_idx: (\d+)", block)
        loc = re.search(r"placement: tagged Valid Location\{ x: fromInteger\((\d+)\), "
                        r"y: fromInteger\((\d+)\)", block)
        if not io or not loc:
            raise ValueError("Unrecognized tensor I/O configuration")
        key = (io[1], loc[1], loc[2], io[2])
        if key in ports:
            raise ValueError(f"Multiple streams on tensor port {key}")
        ports[key] = []
    return ports


def _spacing(events, first, last):
    gaps = [b - a for a, b in pairwise(events[first - 1:last])]
    if min(gaps) <= 0:
        raise ValueError("Invocation timestamps must increase")
    return dict(mean=mean(gaps), minimum=min(gaps), maximum=max(gaps), timestamps=events)


def _feedback_ports(config, chunks, *, trip_count=None):
    """Find all three Select feedback ports for a local loop or the merge."""
    keys = []
    pattern = re.compile(r"tagged Tag_Select SelectConfig \{[^}]*?feedback_input_idx: (\d+)"
                         r"[^}]*?num_contexts: (\d+)")
    for block in config.split("order_index:"):
        loc = re.search(r"placement: tagged Valid Location\{ x: fromInteger\((\d+)\), "
                        r"y: fromInteger\((\d+)\)", block)
        if not loc:
            continue
        # A single group may host multiple Selects on different ports.
        for select in pattern.finditer(block):
            if int(select[2]) != chunks:
                continue
            if trip_count is not None and f"trip_count: {trip_count}," not in select[0]:
                continue
            keys.append(("Feedback", loc[1], loc[2], select[1]))
    if len(keys) != 3 or len(set(keys)) != 3:
        raise ValueError(f"Expected three distinct FlashDecode loops, found {keys}")
    return keys


def _busiest_link(routes, blocks):
    """Data-only bandwidth bound for the single-chip XY fabric in this fixture."""
    counts = Counter()
    for (x, y, dx, dy), n in routes.items():
        while x != dx:
            nx = x + (1 if dx > x else -1)
            counts[x, y, nx, y] += n
            x = nx
        while y != dy:
            ny = y + (1 if dy > y else -1)
            counts[x, y, x, ny] += n
            y = ny
    if counts:
        (x, y, dx, dy), n = counts.most_common(1)[0]
        return dict(source=[x, y], destination=[dx, dy], data_flits=n, flits_per_step=n / blocks)


def _block_interval(events, batch, steps):
    """Measure the central half of each invocation without crossing a boundary."""
    lo, hi = steps // 4, 3 * steps // 4
    samples = [(events[i + hi] - events[i + lo]) / (hi - lo)
               for i in range(0, batch * steps, steps)]
    return dict(mean=mean(samples[1:-1] or samples), per_invocation=samples)


def require_flash_ii_one(ii, steps):
    """Check individual output gaps and all three local feedback streams."""
    output = ii["output_cycles"]
    if output["minimum"] != steps or output["maximum"] != steps:
        raise ValueError(f"Expected {steps} cycles/output, observed "
                         f"{output['minimum']}..{output['maximum']}")
    rates = ii.get("feedback_cycles_per_step", {})
    if len(rates) != 3:
        raise ValueError("Expected three local feedback streams")
    for port, rate in rates.items():
        window = rate["per_invocation"][ii["first"] - 1:ii["last"]]
        if len(window) != ii["intervals"] + 1 or any(x != 1 for x in window):
            raise ValueError(f"Expected local II=1 on {port}, observed {window}")


def measure_intervals(config, trace, case, batch, steps, first, last, *, chunks=None):
    """Window endpoints are one-based invocation numbers, both inclusive."""
    if case == "masked" or not 1 <= first < last <= batch:
        raise ValueError("II requires a static case and two or more invocations in range")
    ports = _tensor_ports(config)
    feedback = []
    merge = []
    if chunks and case.removesuffix("-ordered") in ("flash", "flash-scan", "flash-tuple") and steps >= 4:
        trips = steps if case == "flash-scan" and chunks == 1 else None
        feedback = _feedback_ports(config, chunks, trip_count=trips)
        if chunks > 1 or case == "flash-scan":
            merge = _feedback_ports(config, 1, trip_count=chunks)
        ports.update({key: [] for key in feedback + merge})
    routes = Counter()
    for line in trace:
        match = _TILE.match(line)
        if match:
            cc, direction, port, sx, sy, dx, dy = match.groups()
            if direction.startswith("CU"):
                key = ("Read", sx, sy, port)
                routes[int(sx), int(sy), int(dx), int(dy)] += 1
            elif ("Feedback", dx, dy, port) in ports:
                key = ("Feedback", dx, dy, port)
            else:
                key = ("Write", dx, dy, port)
            if key in ports:
                ports[key].append(int(cc))

    reads = [times for key, times in ports.items() if key[0] == "Read"]
    writes = [times for key, times in ports.items() if key[0] == "Write"]
    name = case.removesuffix("-ordered")
    expected_inputs = 2 if name in ("flash", "flash-scan", "flash-tuple") else len(name.split("+"))
    if len(reads) != expected_inputs or len(writes) != 1:
        raise ValueError(f"Unexpected tensor ports for {case}: {list(ports)}")
    output_tiles = steps if case == "scan" else 1
    for key, times in ports.items():
        count = output_tiles if key[0] == "Write" else steps
        expected = batch * (chunks if key in merge else count)
        if len(times) != expected:
            raise ValueError(f"Port {key}: expected {expected} data tiles, saw {len(times)}")

    # An invocation has started on all inputs when each has injected its first tile.
    starts = [max(times[i] for times in reads) for i in range(0, batch * steps, steps)]
    finishes = writes[0][output_tiles - 1::output_tiles]
    report = dict(first=first, last=last, intervals=last - first,
                  input_cycles=_spacing(starts, first, last),
                  output_cycles=_spacing(finishes, first, last))
    report["output_cycles_per_step"] = report["output_cycles"]["mean"] / steps
    report["busiest_xy_link"] = _busiest_link(routes, batch * steps)
    if steps >= 4:
        aligned = [max(group) for group in zip(*reads)]
        report["input_cycles_per_step"] = _block_interval(aligned, batch, steps)
        for label, keys, length in (("feedback_cycles_per_step", feedback, steps),
                                    ("combine_cycles_per_partial", merge, chunks)):
            if keys and length >= 4:
                report[label] = {
                    f"({key[1]},{key[2]}) port {key[3]}": _block_interval(ports[key], batch, length)
                    for key in keys
                }
    return report
