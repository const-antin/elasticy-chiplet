# Cross-simulator trace correlation (dfsim ↔ bluesim)

Correlates per-channel traffic between the two simulators that share a compiler
front end: **dfsim** (DAM dataflow sim, no packing — logs every edge) and
**bluesim** (Bluespec hardware sim, packs operators — only group-external edges
cross the interconnect and get logged).

Both pipelines tag each protobuf edge with a stable
`corr_key = "{producer_op_id}:{out_stream_idx}"`. The analyzer joins the two
traces on that key and compares **token-stream structure** (stop-token nesting →
reconstructed shape + per-level token counts), classifying every channel as
`match` / `count_mismatch` / `shape_mismatch` / `dfsim_only` / `bluesim_only`.

> Only **cross-group original edges** are comparable. dfsim logs intra-group and
> synthetic edges too (they show up as `dfsim_only` — expected, not a failure).
> Matmul is a monolithic `Map` in dfsim but a `SystolicArray` in bluesim, so
> systolic-internal edges have no counterpart by construction.

## Prerequisites

- The bluesim per-flit interconnect log is gated by a build define. Build/run
  elasticy with:
  ```
  BSC_DEFS="-D DEBUG_INTERCONNECT"
  ```
  (hook: `hardware/res/Include_Makefile.mk`). Without it the analyzer reports
  `debug_interconnect_enabled: false` and everything looks `dfsim_only`.
- Use the repo venv (`emit_dfsim_reader_hex.py` needs numpy): run all Python via
  `.venv/bin/python`.

## Produce the four input artifacts

Run dfsim and PnR (writes `dfsim_graph.json` + `dfsim_trace.jsonl`, and
`graph/bluesim_channel_map.json` + `PackedConfigs.bsv`):

```bash
.venv/bin/python scripts/run_flow.py <program> -d -p [--skip-fabric-capacity-check]
```

Then run bluesim (`-e`) **with the define above** to get a fresh
`elasticy_bluesim.log` from the *same* PnR. (Using a stale log still validates
the join but not the per-channel verdicts.)

## Stage 2 — analyze

```bash
.venv/bin/python scripts/correlate_traces.py \
  --dfsim-graph example/out/<program>/compiler/dfsim_graph.json \
  --dfsim-trace example/out/<program>/compiler/dfsim_trace.jsonl \
  --bluesim-log example/out/<program>/compiler/elasticy_bluesim.log \
  --channel-map example/out/<program>/compiler/graph/bluesim_channel_map.json \
  --out         example/out/<program>/compiler/analysis/trace_correlation.json
```

Prints a summary (`match / count_mismatch / shape_mismatch / dfsim_only /
bluesim_only`) and writes the result JSON.

## Stage 3 — visualize

```bash
.venv/bin/python scripts/visualize_trace_correlation.py \
  --result      example/out/<program>/compiler/analysis/trace_correlation.json \
  --dfsim-graph example/out/<program>/compiler/dfsim_graph.json \
  --out         example/out/<program>/compiler/analysis/trace_correlation.html
```

Open the HTML: color-coded DAG + filterable table (green=match, amber=count
mismatch, red=shape mismatch, grey=dfsim-only, purple=bluesim-only). `--dfsim-graph`
is optional (adds producer→consumer topology).

## Sanity checks

- `meta.debug_interconnect_enabled` should be `true`.
- `bluesim_only` should be ~0 (non-zero ⇒ stale/mismatched channel map).
- Every bluesim cross-group `corr_key` should appear in dfsim — quick check:
  ```bash
  .venv/bin/python - <<'PY'
  import json
  D="example/out/<program>/hwsim"
  df={e['corr_key'] for e in json.load(open(f"{D}/dfsim_graph.json"))['edges'] if e.get('corr_key')}
  bl={e['corr_key'] for e in json.load(open(f"{D}/graph/bluesim_channel_map.json"))['edges'] if e.get('corr_key')}
  print("shared", len(df&bl), "bluesim-only", len(bl-df))
  PY
  ```
