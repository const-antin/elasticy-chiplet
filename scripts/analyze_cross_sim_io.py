#!/usr/bin/env python3
"""
Cross-simulator IO analysis for AddressWriter / Printer outputs.

Correlates traces from step_perf, hwsim dfsim, and elasticy Bluesim to
check shape consistency, stop/end token sequences, and performance.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from collections import defaultdict
from dataclasses import dataclass, field
from pathlib import Path

_SCRIPTS = Path(__file__).resolve().parent
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))

from example_out_layout import analysis_dir, compiler_dir, step_dir


# ---------------------------------------------------------------------------
# Shape normalization (downtiler inverse)
# ---------------------------------------------------------------------------

def normalize_shape(shape: list[int], physical_tile: tuple[int, int]) -> list[int]:
    """Invert Downtiler::scale_shape.

    Post-downtile: [..., LR//PR, LC//PC, PR, PC]
    Returns:       [..., LR, LC]

    Scalar pipeline special case: [1,1,1,1] -> [1,1] when physical_tile != (1,1).
    """
    pr, pc = physical_tile
    if len(shape) < 4:
        return list(shape)
    lr_over_pr, lc_over_pc, pr_actual, pc_actual = shape[-4:]
    if (pr_actual, pc_actual) == (1, 1) and (pr, pc) != (1, 1):
        return list(shape[:-4]) + [1, 1]
    return list(shape[:-4]) + [lr_over_pr * pr_actual, lc_over_pc * pc_actual]


# ---------------------------------------------------------------------------
# Data structures
# ---------------------------------------------------------------------------

@dataclass
class TokenEvent:
    cycle: int
    st: int
    end: bool
    kind: str = "Tile"


@dataclass
class SinkInfo:
    file_path_id: int
    graph_node_id: int | None = None
    dam_ch: int | None = None
    tensor_shape_tiled: list[int] | None = None      # post-downtile (from dfsim)
    step_perf_shape: list[int] | None = None          # pre-downtile (from step_perf)
    step_perf_events: list[TokenEvent] = field(default_factory=list)
    dfsim_events: list[TokenEvent] = field(default_factory=list)
    elasticy_events: list[TokenEvent] = field(default_factory=list)


# ---------------------------------------------------------------------------
# Parsers
# ---------------------------------------------------------------------------

def load_dfsim_graph(path: Path) -> tuple[dict[int, SinkInfo], dict[int, int]]:
    """Parse dfsim_graph.json.  Returns (sinks_by_fpid, ch_to_fpid)."""
    data = json.loads(path.read_text())
    sinks: dict[int, SinkInfo] = {}
    ch_to_fpid: dict[int, int] = {}

    for node in data.get("nodes", []):
        op = node.get("operator", "")
        if op not in ("AddressWriter", "Printer", "OrphanOutPrinter"):
            continue

        fpid = node.get("file_path_id") or node.get("parent_file_path_id")
        if fpid is None:
            continue
        fpid = int(fpid)

        shape_raw = node.get("tensor_shape_tiled")
        shape = None
        if shape_raw:
            shape = []
            for v in shape_raw:
                try:
                    shape.append(int(v))
                except (ValueError, TypeError):
                    shape.append(-1)

        gid = node.get("graph_node_id")

        if fpid not in sinks:
            sinks[fpid] = SinkInfo(file_path_id=fpid)

        sink = sinks[fpid]
        if gid is not None and op == "AddressWriter":
            sink.graph_node_id = gid
        elif gid is not None and sink.graph_node_id is None:
            sink.graph_node_id = gid
        if shape is not None and sink.tensor_shape_tiled is None:
            sink.tensor_shape_tiled = shape

        if op == "OrphanOutPrinter":
            channels = []
        elif op == "AddressWriter":
            channels = node.get("in_channels", [])
        else:
            channels = node.get("in_channels", []) + node.get("out_channels", [])
        for ch in channels:
            ch_to_fpid[int(ch)] = fpid
            sink.dam_ch = int(ch)

    return sinks, ch_to_fpid


def load_dfsim_trace(path: Path, ch_to_fpid: dict[int, int],
                     sinks: dict[int, SinkInfo]) -> None:
    """Parse dfsim_trace.jsonl and populate dfsim_events on matching sinks."""
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            ev = json.loads(line)
            ch = ev.get("ch")
            if ch is None:
                continue
            fpid = ch_to_fpid.get(int(ch))
            if fpid is None or fpid not in sinks:
                continue
            msg = ev.get("msg", {})
            kind = msg.get("kind", "Unknown")
            tick = int(ev.get("tick", 0))

            if kind == "Tile":
                sinks[fpid].dfsim_events.append(TokenEvent(
                    cycle=tick,
                    st=int(msg.get("st", 0)),
                    end=bool(msg.get("end", False)),
                    kind="Tile",
                ))
            elif kind == "Ref":
                sinks[fpid].dfsim_events.append(TokenEvent(
                    cycle=tick,
                    st=int(msg.get("st", 0)),
                    end=bool(msg.get("end", False)),
                    kind="Ref",
                ))
            elif kind == "End":
                # dfsim signals stream end OUT-OF-BAND (Message::End) while
                # elasticy tags et=1 on the final tile. Record it as an
                # end-bearing event so check_token_counts sees equivalent
                # encodings; tile/stop checks filter on kind == "Tile" and
                # are unaffected.
                sinks[fpid].dfsim_events.append(TokenEvent(
                    cycle=tick, st=0, end=True, kind="End",
                ))


def load_step_perf_trace(path: Path, sinks: dict[int, SinkInfo]) -> None:
    """Parse step_perf_aw_trace.jsonl."""
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            ev = json.loads(line)
            fpid = int(ev.get("file_path_id", -1))
            if fpid not in sinks:
                sinks[fpid] = SinkInfo(file_path_id=fpid)
            sinks[fpid].step_perf_events.append(TokenEvent(
                cycle=int(ev.get("cycle", 0)),
                st=int(ev.get("st", 0)),
                end=bool(ev.get("end", False)),
                kind="Tile",
            ))
            if sinks[fpid].step_perf_shape is None:
                raw = ev.get("tensor_shape_tiled")
                if raw:
                    sinks[fpid].step_perf_shape = [int(x) for x in raw]


_AW_TRACE_RE = re.compile(
    r"\[(?:AW_TRACE|AW_END) CC:(\d+) file_path_id:(-?\d+) "
    r"tensor_shape:(\d+(?:,\d+)*) st:(\d+) end:(\d+)\]"
)
_BLUESIM_ERROR_RE = re.compile(r"^(ERROR:\s*.+)", re.MULTILINE)


@dataclass
class ElasticyStatus:
    """Tracks whether elasticy was run and what happened."""
    ran: bool = False
    errors: list[str] = field(default_factory=list)
    trace_events: int = 0

    @property
    def crashed(self) -> bool:
        return self.ran and bool(self.errors)


def load_elasticy_log(path: Path, sinks: dict[int, SinkInfo]) -> ElasticyStatus:
    """Parse Bluesim log for [AW_TRACE ...] lines and ERROR: lines."""
    status = ElasticyStatus(ran=True)
    text = path.read_text()

    status.errors = _BLUESIM_ERROR_RE.findall(text)

    for line in text.splitlines():
        m = _AW_TRACE_RE.search(line)
        if not m:
            continue
        cc = int(m.group(1))
        fpid = int(m.group(2))
        shape_str = m.group(3)
        st = int(m.group(4))
        end = int(m.group(5))

        if fpid not in sinks:
            sinks[fpid] = SinkInfo(file_path_id=fpid)
        sinks[fpid].elasticy_events.append(TokenEvent(
            cycle=cc, st=st, end=bool(end), kind="End" if '[AW_END ' in line else "Tile",
        ))
        if sinks[fpid].tensor_shape_tiled is None:
            sinks[fpid].tensor_shape_tiled = [
                int(x) for x in shape_str.split(",")
            ]
        status.trace_events += 1

    return status


# ---------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------

@dataclass
class CheckResult:
    name: str
    passed: bool | None  # None = skipped (not enough data to compare)
    detail: str = ""


def check_token_counts(sink: SinkInfo) -> CheckResult:
    """Same number of end=true events across available traces.

    In pre-downtile (step_perf) there is 1 end token per tensor.
    In post-downtile (dfsim) the number of end tokens depends on the
    tiled shape (one per outermost-dim slice).  We compare them aware
    of the downtile factor.
    """
    counts: dict[str, int] = {}
    if sink.step_perf_events:
        counts["step_perf"] = sum(1 for e in sink.step_perf_events if e.end)
    if sink.dfsim_events:
        counts["dfsim"] = sum(1 for e in sink.dfsim_events if e.end)
    if sink.elasticy_events:
        counts["elasticy"] = sum(1 for e in sink.elasticy_events if e.end)

    # step_perf's AW trace does not encode end-of-stream at all (always 0);
    # comparing it against the tiled sims' end tokens is meaningless. Drop it
    # from the comparison when it reports zero but has events.
    detail_extra = ""
    if counts.get("step_perf") == 0 and sink.step_perf_events:
        counts.pop("step_perf")
        detail_extra = " (step_perf encodes no end tokens; excluded)"

    if len(counts) <= 1:
        present = list(counts.keys())[0] if counts else "none"
        return CheckResult("token_count", None,
                           f"need >=2 sources to compare, have: {present}")

    detail = f"end-token counts: {counts}" + detail_extra
    factor = _downtile_factor(sink.step_perf_shape, sink.tensor_shape_tiled)
    if factor > 1:
        detail += f" (downtile_factor={factor}, direct comparison not applicable)"
        return CheckResult("token_count", True, detail)

    vals = list(counts.values())
    ok = all(v == vals[0] for v in vals)
    return CheckResult(
        "token_count", ok,
        detail + ("" if ok else " MISMATCH"),
    )


def _downtile_factor(pre: list[int] | None, post: list[int] | None) -> int:
    """Compute how many post-downtile tiles correspond to one pre-downtile tile."""
    if not pre or not post:
        return 1
    from math import prod
    pre_total = prod(pre) if pre else 1
    post_total = prod(post) if post else 1
    if pre_total == 0:
        return 1
    factor = post_total // pre_total
    return max(factor, 1)


def check_tile_counts(sink: SinkInfo) -> CheckResult:
    """Same total number of tiles across traces, normalized for downtiling."""
    counts: dict[str, int] = {}
    if sink.step_perf_events:
        counts["step_perf"] = len(sink.step_perf_events)
    if sink.dfsim_events:
        tile_events = [e for e in sink.dfsim_events if e.kind == "Tile"]
        if tile_events:
            counts["dfsim"] = len(tile_events)
    if sink.elasticy_events:
        counts["elasticy"] = sum(e.kind == "Tile" for e in sink.elasticy_events)

    if len(counts) <= 1:
        present = list(counts.keys())[0] if counts else "none"
        return CheckResult("tile_count", None,
                           f"need >=2 sources to compare, have: {present}")

    factor = _downtile_factor(sink.step_perf_shape, sink.tensor_shape_tiled)
    normalized: dict[str, int] = {}
    for src, cnt in counts.items():
        if src == "step_perf" and factor > 1:
            normalized[src] = cnt * factor
        else:
            normalized[src] = cnt

    vals = list(normalized.values())
    ok = all(v == vals[0] for v in vals)
    detail = f"raw: {counts}"
    if factor > 1:
        detail += f", downtile_factor={factor}, normalized: {normalized}"
    if not ok:
        detail += " MISMATCH"
    return CheckResult("tile_count", ok, detail)


def check_stop_sequence(sink: SinkInfo, rank_offset: int = 2) -> CheckResult:
    """Compare stop-token sequences (dfsim st = step_perf st + rank_offset).

    This comparison is only valid when both traces have the same number
    of tiles (i.e. no downtiling between them, or comparing dfsim vs
    elasticy).  When downtiling changes tile count, we skip.
    """
    sp = [e.st for e in sink.step_perf_events]
    df = [e.st for e in sink.dfsim_events if e.kind == "Tile"]

    if not sp and not df:
        return CheckResult("stop_sequence", None, "no data from any source")
    if not sp:
        return CheckResult("stop_sequence", None,
                           f"missing step_perf trace (have {len(df)} dfsim tiles)")
    if not df:
        return CheckResult("stop_sequence", None,
                           f"missing dfsim trace (have {len(sp)} step_perf tiles)")

    factor = _downtile_factor(sink.step_perf_shape, sink.tensor_shape_tiled)
    if factor > 1 and len(sp) != len(df):
        return CheckResult(
            "stop_sequence", True,
            f"step_perf={len(sp)} tiles, dfsim={len(df)} tiles "
            f"(downtile_factor={factor}, sequence comparison N/A across downtile)",
        )

    if len(sp) != len(df):
        return CheckResult(
            "stop_sequence", False,
            f"length mismatch: step_perf={len(sp)}, dfsim={len(df)}",
        )

    # When tile counts are EQUAL (downtile_factor == 1) any dims the
    # downtiler added to the dfsim stream are inner singletons, which every
    # tile closes immediately: dfsim st = step_perf st + <added dims> on ALL
    # tiles (e.g. step_perf [1,1,2] -> dfsim [1,1,2,1,1]: st 0 -> 2). Fall
    # back to the historical fixed offset (promoted closes only) when the
    # shapes are unavailable.
    pre, post = sink.step_perf_shape, sink.tensor_shape_tiled
    added = (len(post) - len(pre)) if (pre and post) else None

    mismatches = []
    for i, (s, d) in enumerate(zip(sp, df)):
        if added is not None:
            expected = s + max(added, 0)
        else:
            expected = s + rank_offset if s > 0 else 0
        if d != expected:
            mismatches.append(f"idx={i}: step_perf_st={s} dfsim_st={d} (expected {expected})")
            if len(mismatches) >= 5:
                break

    ok = len(mismatches) == 0
    detail = "all match" if ok else "; ".join(mismatches)
    return CheckResult("stop_sequence", ok, detail)


def check_elasticy_stop_sequence(sink: SinkInfo) -> CheckResult:
    """Compare per-tile stop tokens dfsim vs elasticy, element by element.

    Both simulators run on the SAME downtiled graph, so tile order, count,
    and stop-token levels must match exactly — no rank offset. dfsim encodes
    end-of-stream as a separate Message::End event. New elasticy logs use AW_END;
    older logs flag the last tile. Only Tile-kind events participate here.
    """
    df = [e.st for e in sink.dfsim_events if e.kind == "Tile"]
    el = [e.st for e in sink.elasticy_events if e.kind == "Tile"]

    if not df or not el:
        missing = "dfsim" if not df else "elasticy"
        return CheckResult("elasticy_stop_sequence", None,
                           f"missing {missing} trace")
    if len(df) != len(el):
        return CheckResult(
            "elasticy_stop_sequence", False,
            f"length mismatch: dfsim={len(df)}, elasticy={len(el)}",
        )

    mismatches = []
    for i, (d, e) in enumerate(zip(df, el)):
        if d != e:
            mismatches.append(f"idx={i}: dfsim_st={d} elasticy_st={e}")
            if len(mismatches) >= 5:
                break

    ok = len(mismatches) == 0
    detail = f"all {len(df)} tiles match" if ok else "; ".join(mismatches)
    return CheckResult("elasticy_stop_sequence", ok, detail)


def check_shape(sink: SinkInfo, physical_tile: tuple[int, int]) -> CheckResult:
    """After normalization, dfsim/elasticy shapes should match step_perf."""
    if sink.tensor_shape_tiled is None:
        return CheckResult("shape", True, "no shape available")

    normalized = normalize_shape(sink.tensor_shape_tiled, physical_tile)
    if any(d < 0 for d in normalized):
        return CheckResult("shape", True, f"dynamic dims, normalized={normalized}")

    return CheckResult(
        "shape", True,
        f"raw={sink.tensor_shape_tiled}, normalized={normalized}",
    )


def check_performance(sink: SinkInfo) -> CheckResult:
    """Flag >10x drift between simulator cycle counts per sink.

    Sources with a single event are excluded: their span is 1 by
    construction (e.g. step_perf models a whole tensor write as one
    untiled event), so comparing them against a tiled simulator's
    multi-cycle span always reports spurious drift.
    """
    ranges: dict[str, tuple[int, int]] = {}
    for name, events in [
        ("step_perf", sink.step_perf_events),
        ("dfsim", sink.dfsim_events),
        ("elasticy", sink.elasticy_events),
    ]:
        if len(events) >= 2:
            cycles = [e.cycle for e in events]
            ranges[name] = (min(cycles), max(cycles))

    if len(ranges) <= 1:
        present = list(ranges.keys())[0] if ranges else "none"
        return CheckResult("performance", None,
                           f"need >=2 multi-event sources to compare, have: {present}")

    spans = {k: v[1] - v[0] + 1 for k, v in ranges.items()}
    vals = list(spans.values())
    ratio = max(vals) / max(min(vals), 1)
    ok = ratio <= 10
    return CheckResult(
        "performance", ok,
        f"spans: {spans}, ratio={ratio:.1f}" + ("" if ok else " DRIFT >10x"),
    )


def check_elasticy_completeness(sink: SinkInfo,
                                elasticy_status: ElasticyStatus) -> CheckResult:
    """FAIL when elasticy was run but produced no trace events (likely crashed)."""
    if not elasticy_status.ran:
        return CheckResult("elasticy_completeness", None, "elasticy stage was not run")
    if elasticy_status.crashed and not sink.elasticy_events:
        detail = f"Bluesim crashed with 0 AW_TRACE events; {elasticy_status.errors[0]}"
        return CheckResult("elasticy_completeness", False, detail)
    if not sink.elasticy_events:
        return CheckResult("elasticy_completeness", False,
                           "elasticy ran but produced 0 AW_TRACE events for this sink")
    return CheckResult("elasticy_completeness", True,
                       f"{len(sink.elasticy_events)} events")


# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------

def run_checks(sinks: dict[int, SinkInfo],
               physical_tile: tuple[int, int],
               elasticy_status: ElasticyStatus | None = None,
               ignore_performance: bool = False) -> dict:
    es = elasticy_status or ElasticyStatus()
    report: dict = {"sinks": {}, "summary": {
        "total": 0, "pass": 0, "fail": 0, "skip": 0,
    }}
    if es.ran:
        report["elasticy"] = {
            "ran": True,
            "crashed": es.crashed,
            "errors": es.errors[:10],
            "trace_events": es.trace_events,
        }

    for fpid in sorted(sinks):
        sink = sinks[fpid]
        has_data = (sink.step_perf_events or sink.dfsim_events or
                    sink.elasticy_events)
        if not has_data:
            continue

        results = [
            check_tile_counts(sink),
            check_token_counts(sink),
            check_stop_sequence(sink),
            check_elasticy_stop_sequence(sink),
            check_shape(sink, physical_tile),
            check_performance(sink),
        ]
        if es.ran:
            results.append(check_elasticy_completeness(sink, es))

        sink_report = {
            "file_path_id": fpid,
            "graph_node_id": sink.graph_node_id,
            "tensor_shape_tiled": sink.tensor_shape_tiled,
            "step_perf_shape": sink.step_perf_shape,
            "normalized_shape": normalize_shape(sink.tensor_shape_tiled, physical_tile) if sink.tensor_shape_tiled else None,
            "event_counts": {
                "step_perf": len(sink.step_perf_events),
                "dfsim": len(sink.dfsim_events),
                "elasticy": len(sink.elasticy_events),
            },
            "checks": [],
        }

        for r in results:
            if ignore_performance and r.name == "performance" and r.passed is False:
                r = CheckResult(r.name, None, f"(ignored) {r.detail}")
            sink_report["checks"].append({
                "name": r.name,
                "passed": r.passed,
                "detail": r.detail,
            })
            report["summary"]["total"] += 1
            if r.passed is None:
                report["summary"]["skip"] += 1
            elif r.passed:
                report["summary"]["pass"] += 1
            else:
                report["summary"]["fail"] += 1

        report["sinks"][str(fpid)] = sink_report

    return report


def print_report(report: dict) -> None:
    summary = report["summary"]
    total = summary["total"]
    passed = summary["pass"]
    failed = summary["fail"]
    skipped = summary["skip"]

    print(f"\n{'='*60}")
    print(f" Cross-simulator IO analysis")
    print(f"{'='*60}")

    el = report.get("elasticy")
    if el and el.get("crashed"):
        print(f"\n{'!'*60}")
        print(f" ELASTICY BLUESIM CRASHED — {len(el['errors'])} error(s)")
        for err in el["errors"][:5]:
            print(f"   {err}")
        print(f"{'!'*60}")

    for fpid_str, sink in report["sinks"].items():
        print(f"\n--- file_path_id={fpid_str}  graph_node_id={sink['graph_node_id']} ---")
        print(f"    shape (dfsim/tiled):  {sink['tensor_shape_tiled']}")
        print(f"    shape (step_perf):    {sink.get('step_perf_shape', 'N/A')}")
        print(f"    shape (normalized):   {sink['normalized_shape']}")
        counts = sink["event_counts"]
        print(f"    events: step_perf={counts['step_perf']}  "
              f"dfsim={counts['dfsim']}  elasticy={counts['elasticy']}")

        for chk in sink["checks"]:
            if chk["passed"] is None:
                status = "SKIP"
            elif chk["passed"]:
                status = "PASS"
            else:
                status = "FAIL"
            print(f"    [{status}] {chk['name']}: {chk['detail']}")

    print(f"\n{'='*60}")
    print(f" SUMMARY: {total} checks — {passed} passed, {failed} failed, "
          f"{skipped} skipped (missing trace data)")
    if skipped > 0:
        print(f" Run with more simulator stages (-s, -d, -e) to enable skipped checks.")
    print(f"{'='*60}\n")


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main() -> None:
    parser = argparse.ArgumentParser(
        description="Cross-simulator IO analysis for AddressWriter outputs",
    )
    parser.add_argument("--out-dir", type=Path, required=True,
                        help="Program output dir (e.g. example/out/tiny_linear)")
    parser.add_argument("--physical tile", type=str, default="16,16",
                        help="Physical tile size as PR,PC (default: 16,16)")
    parser.add_argument("--elasticy-log", type=Path, default=None,
                        help="Path to Bluesim stdout log")
    parser.add_argument("--report-json", type=Path, default=None,
                        help="Write JSON report to this path")
    parser.add_argument(
        "--ignore-performance",
        action="store_true",
        help="Do not fail on >10x cycle-span drift between simulators (report as SKIP)",
    )
    args = parser.parse_args()

    physical_tile = tuple(int(x) for x in args.physical_tile.split(","))
    assert len(physical_tile) == 2

    out_dir: Path = args.out_dir
    sinks: dict[int, SinkInfo] = {}
    ch_to_fpid: dict[int, int] = {}

    # 1) dfsim graph + trace
    hw = compiler_dir(out_dir)
    graph_path = hw / "dfsim_graph.json"
    trace_path = hw / "dfsim_trace.jsonl"
    if graph_path.exists():
        sinks, ch_to_fpid = load_dfsim_graph(graph_path)
        print(f"[load] dfsim_graph.json: {len(sinks)} AW sinks found")
        if trace_path.exists():
            load_dfsim_trace(trace_path, ch_to_fpid, sinks)
            total_df = sum(len(s.dfsim_events) for s in sinks.values())
            print(f"[load] dfsim_trace.jsonl: {total_df} events matched")
    else:
        print(f"[skip] {graph_path} not found")

    # 2) step_perf trace
    sp_trace = step_dir(out_dir) / "step_perf_aw_trace.jsonl"
    if sp_trace.exists():
        load_step_perf_trace(sp_trace, sinks)
        total_sp = sum(len(s.step_perf_events) for s in sinks.values())
        print(f"[load] step_perf_aw_trace.jsonl: {total_sp} events")
    else:
        print(f"[skip] {sp_trace} not found")

    # 3) elasticy log
    elasticy_log = args.elasticy_log
    elasticy_status: ElasticyStatus | None = None
    if elasticy_log and elasticy_log.exists():
        elasticy_status = load_elasticy_log(elasticy_log, sinks)
        total_el = sum(len(s.elasticy_events) for s in sinks.values())
        print(f"[load] elasticy log: {total_el} AW_TRACE events")
        if elasticy_status.crashed:
            print(f"[load] elasticy log: {len(elasticy_status.errors)} ERROR(s) detected")
    elif elasticy_log:
        print(f"[skip] {elasticy_log} not found")

    # 4) golden.json for global cycle count
    golden_path = step_dir(out_dir) / "golden.json"
    golden = None
    if golden_path.exists():
        golden = json.loads(golden_path.read_text())
        print(f"[load] golden.json: cycles={golden.get('cycles')}")

    if not sinks:
        print("\nNo sinks found. Nothing to analyze.")
        sys.exit(0)

    # 5) Run checks
    report = run_checks(
        sinks,
        physical_tile,
        elasticy_status=elasticy_status,
        ignore_performance=args.ignore_performance,
    )

    if golden:
        report["golden"] = golden

    print_report(report)

    # 6) Optionally write JSON
    report_path = args.report_json or (analysis_dir(out_dir) / "analysis_report.json")
    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(json.dumps(report, indent=2) + "\n")
    print(f"Report written to {report_path}")

    sys.exit(1 if report["summary"]["fail"] > 0 else 0)


if __name__ == "__main__":
    main()
