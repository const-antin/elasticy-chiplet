#!/usr/bin/env python3
"""Compare the user-approved 104-case isolated PMU throughput sweep."""
import argparse
import hashlib
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import membench


def load(root, system="small"):
    if system == "small":
        root = root / "small"
    points = {}
    for mode, spec in membench.MODES.items():
        for limit in spec["limits"]:
            path = root / ("" if mode == "baseline" else mode) / f"storage_limit_{limit}" / "results.json"
            result = json.loads(path.read_text())
            if (result["mode"], result["storage_limit"], result["system"]) != (mode, limit, system):
                raise ValueError(f"incorrect sweep identity: {path}")
            sizes = [point["tiles"] for point in result["points"]]
            # The accepted saved sweep excludes retile N=512 and N=1024.
            expected_sizes = [n for n in spec["sizes"]
                              if not mode.startswith("retile_") or n <= 256]
            if sorted(sizes) != sorted(expected_sizes):
                raise ValueError(f"missing or duplicate points: {path}")
            for point in result["points"]:
                if point["payload_correctness"]["status"] != "passed":
                    raise ValueError(f"payload check did not pass: {path}")
                for port in spec["targets"]:
                    timing = point[port]
                    if timing["count"] <= 0 or timing["last_cycle"] <= timing["first_cycle"]:
                        raise ValueError(f"invalid timing: {path}")
                    points[mode, limit, point["tiles"], port] = timing
    return points


def compare(before, after):
    if before.keys() != after.keys():
        raise ValueError("sweep points do not match")
    rows = []
    for key in sorted(before):
        old, new = before[key], after[key]
        if old["count"] != new["count"]:
            raise ValueError(f"flit count changed: {key}")
        old_span = old["last_cycle"] - old["first_cycle"]
        new_span = new["last_cycle"] - new["first_cycle"]
        rows.append(dict(mode=key[0], limit=key[1], tiles=key[2], port=key[3],
                         before=old["count"] / old_span, after=new["count"] / new_span,
                         extra_cycles=new_span - old_span, regression=new_span > old_span))
    return rows


def load_pdf_reference(assessment):
    """Use the same newest-passing precedence as throughput-assessment/plot.py.

    Check the archived graph input hashes so a changed result cannot silently
    become the baseline. Keep the source of every selected point reviewable.
    """
    root = assessment.parents[2]
    hashes = json.loads((assessment / "graph-inputs.json").read_text())["input_sha256"]
    selected, sources = {}, {}
    for relative in (
        "bounded-validation/shared-input-fix/full-sweep",
        "incremental-drain-cooldown/full",
        "store-cooldown-first-tile/full",
        "short-profile/cleanup/attempt2/full",
        "short-profile/cleanup/attempt2/short-sweep/full",
    ):
        for path in sorted((assessment.parent / relative).rglob("results.json")):
            raw = path.read_bytes()
            name = str(path.relative_to(root))
            if hashlib.sha256(raw).hexdigest() != hashes.get(name):
                raise ValueError(f"PDF source hash mismatch: {name}")
            result = json.loads(raw)
            assert result["system"] == "full", path
            mode, limit = result.get("mode", "baseline"), result["storage_limit"]
            if mode not in membench.MODES:
                continue
            spec = membench.MODES[mode]
            for point in result["points"]:
                n = point["tiles"]
                if n not in spec["sizes"] or (mode.startswith("retile") and n > 256):
                    continue
                if point["payload_correctness"]["status"] != "passed":
                    raise ValueError(f"PDF source payload failure: {name}")
                for port in spec["targets"]:
                    key = mode, limit, n, port
                    selected[key] = point[port]
                    sources[key] = name
    return selected, sources


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--system", choices=("small", "full", "dam"), default="small")
    parser.add_argument("--pdf-reference", action="store_true",
                        help="before is the throughput-assessment directory")
    args = parser.parse_args()
    if args.pdf_reference:
        before, sources = load_pdf_reference(args.before)
    else:
        before, sources = load(args.before, args.system), {}
    rows = compare(before, load(args.after, args.system))
    for row in rows:
        if sources:
            row["reference_source"] = sources[row["mode"], row["limit"], row["tiles"], row["port"]]
    regressions = [row for row in rows if row["regression"]]
    report = dict(system=args.system, reference_system="full" if args.pdf_reference else args.system,
                  cases=len({(r["mode"], r["limit"], r["tiles"]) for r in rows}),
                  rates=len(rows), regressions=regressions, rows=rows)
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(f"{report['cases']} cases, {len(rows)} rates, {len(regressions)} regressions")
    return int(bool(regressions))


if __name__ == "__main__":
    raise SystemExit(main())
