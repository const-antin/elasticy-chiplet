"""Apply and independently audit the approved spatial mapping."""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import tempfile

from .schema import graph_pb2
from .decentralize_mesh import transform
from .rebalance_rope import place
from .audit_mesh import check
from .depths import measure


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    assert not args.destination.exists(), "Preserve prior attempts; use a fresh destination"
    args.destination.parent.mkdir(parents=True, exist_ok=True)
    before = graph_pb2.ProgramGraph.FromString((args.source / "llama_parallel.pb").read_bytes())
    contract = json.loads((args.source / "parallel-kernel-contract.json").read_text())
    with tempfile.TemporaryDirectory(dir=args.destination.parent) as scratch:
        stage = Path(scratch) / "mesh"
        transform(args.source, stage)
        place(stage, args.destination)
    raw = (args.destination / "llama_parallel.pb").read_bytes()
    after = graph_pb2.ProgramGraph.FromString(raw)
    audit = check(before, after, contract)
    audit["graph_sha256"] = hashlib.sha256(raw).hexdigest()
    audit["floating_point_bit_equivalence_claimed"] = False
    audit["simulation_completed"] = False
    audit["depths"] = measure(args.destination)
    (args.destination / "spatial-audit.json").write_text(json.dumps(audit, indent=2) + "\n")
    print(json.dumps({k: v for k, v in audit.items() if k != "depths"}, indent=2))


if __name__ == "__main__":
    main()
