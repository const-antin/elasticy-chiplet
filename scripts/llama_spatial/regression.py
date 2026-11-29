"""Audit a transformed graph and prove that corruptions fail the acceptance gate."""
import argparse
import copy
import json
from pathlib import Path
from .schema import graph_pb2
from .audit_mesh import check, ROLES


def verify(source, destination):
    load = lambda p: graph_pb2.ProgramGraph.FromString((p / "llama_parallel.pb").read_bytes())
    before, after = load(source), load(destination)
    contract = json.loads((source / "parallel-kernel-contract.json").read_text())
    result = check(before, after, contract)
    rejected = []
    for kind in ("duplicate_partial", "remote_add", "changed_read"):
        bad = copy.deepcopy(after)
        if kind == "changed_read":
            op = next(o for o in bad.operators if o.WhichOneof("op_type") == "linear_off_chip_load")
            op.linear_off_chip_load.par_dispatch += 1
        else:
            op = next(o for o in bad.operators if contract["nodes"].get(str(o.id), {}).get("role") in ROLES
                      and o.WhichOneof("op_type") == "binarymap" and o.binarymap.func.HasField("add")
                      and o.binarymap.input_id1 != o.binarymap.input_id2)
            if kind == "duplicate_partial":
                op.binarymap.input_id2 = op.binarymap.input_id1
            else:
                cp = op.chiplet_placement
                cp.shard = (cp.shard + cp.grid_rows * cp.grid_cols // 2) % (cp.grid_rows * cp.grid_cols)
        try:
            check(before, bad, contract)
        except AssertionError:
            rejected.append(kind)
        else:
            raise AssertionError(f"Corruption accepted: {kind}")
    result["negative_fixtures_rejected"] = rejected
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    print(json.dumps(verify(args.source, args.destination), indent=2))
