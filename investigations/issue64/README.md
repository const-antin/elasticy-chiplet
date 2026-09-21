# Issue #64 reproduction

See [REPORT.md](REPORT.md) for the measured cause, exact blocked response,
credit/handshake evidence and potential solutions.

**Result:** the real tiny_linear_two workload stalls with 24-entry data_out queues.
There are zero target resets and no fan-in in the full queues. Two node-origin
readers are incorrectly credit-exempt; full VC0 then prevents a response in VC1
from entering the next router. Changing only the exempt corner to the global
chip origin completes the same workload in 1,419 execution cycles, still at depth 24.

The baseline investigation used commit `958c3343`. The branch now includes
production fixes; see [PRODUCTION.md](PRODUCTION.md). Historical probe and trace
scripts below describe the baseline experiment and may require that revision.
The original `/tmp` model/workload directories are no longer present.

## Historical experiment commands

```sh
# Original behavior; expected to hit the 5,000-cycle limit.
python3.11 investigations/issue64/run_traced_workload.py \
  --run-dir /tmp/issue64-repeat

# One-chip global-corner counterfactual; expected to finish.
python3.11 investigations/issue64/run_traced_workload.py \
  --models /tmp/issue64-corner-models --run-dir /tmp/issue64-corner-repeat
```

The native workers require local Unix sockets. Artifacts and source hashes are
checked by the runner. Raw runs are under `/tmp/issue64-real-trace` (plus an
identical repeat at `/tmp/issue64-real-repeat`) and `/tmp/issue64-corner-run`.
Compact evidence is preserved in `results/`.

## Rebuild through the repository flow

The worktree's pinned submodules and protobufs are already initialized. For a
fresh checkout use `scripts/bootstrap.sh` and `make step-tl-proto`. Python 3.11
has the required Torch installation on this machine; default Python 3.13 does not.
From this worktree, apply passive tracing once with `add_trace.py`, then run:

```sh
python3.11 investigations/issue64/add_trace.py
DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1 \
python3.11 scripts/run_flow.py tiny_linear_two -c -p -x -e \
  --chiplets --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --elasticy-backend dam --dam-scalar-bits 4 --dam-opt-level 0 \
  --dam-max-cycles 5000 --out-dir /tmp/issue64-fresh
```

The source trace adds event logging only. Given the run directory printed by
the flow, invoke `analyze_trace.py`, then `check_credit_ledger.py` and
`check_handshakes.py` on its generated `analysis/events.jsonl`.
`analyze_router_queues.py` reconstructs pending router flits from ICORD events.
Each script provides `--help`.

The tiny standalone BSV probes can be run with:

```sh
bash investigations/issue64/run_probes.sh Issue64CreditProbe Issue64HOLProbe
```

**Scope:** direct alternation at mkVCInputUnit bypasses the real stream and
readiness protocol. Its 200-flit result is not evidence of unbounded legal-program
occupancy. The HOL probe demonstrates same-FIFO blocking locally; the actual
workload's stranded response instead occupies a different VC and is blocked by
the shared ingress readiness condition.
