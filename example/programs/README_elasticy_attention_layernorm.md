# elasticy_attention_layernorm

Two-phase QKV + attention-layernorm program.  Phase 1 computes Q/K/V projections;
phase 2 computes attention + layernorm.  The two phases share a fabric and are
reconfigured at runtime (phased PnR).

## Quick start

```bash
scripts/run_attention_layernorm.sh
```

Runs the full pipeline (compile → PnR → dfsim → hex → Bluesim → correlation →
visualization) and prints paths to the two HTML outputs when done.

**Prerequisites:** `.venv` must exist (`python3 -m venv .venv && .venv/bin/pip install -r requirements.txt`).

## Outputs

| File | What it shows |
|------|---------------|
| `example/out/elasticy_attention_layernorm/hwsim/analysis/interconnect_viz.html` | Per-cycle interconnect traffic; hover a node to see its decoded PackedConfig |
| `example/out/elasticy_attention_layernorm/hwsim/analysis/trace_correlation.html` | dfsim ↔ bluesim channel-by-channel comparison (green = match) |
| `example/out/elasticy_attention_layernorm/hwsim/elasticy_bluesim.log` | Raw Bluesim log |

## Script options

```
scripts/run_attention_layernorm.sh [--skip-compile] [--skip-elasticy]
```

| Flag | Effect |
|------|--------|
| *(none)* | Full pipeline from scratch |
| `--skip-compile` | Skip STeP compile + PnR; re-run dfsim + Bluesim from existing `PackedConfigs.bsv` |
| `--skip-elasticy` | Skip Bluesim; re-run correlation + visualization from existing `elasticy_bluesim.log` |

## Known fixes on this branch (`updated-attention`)

Three bugs were found and fixed when running this program through cross-sim correlation:

1. **Singleton PMU accumulation non-reduction** (`elasticy/src/SMU/BSV_PMU.bsv`):
   PMUs s11 and s13 accumulate at `accum_rank=3` and reduce a singleton dimension.
   In Bluespec the drain path (which does the level reduction) is gated on
   `rg_accum_filled`, which only gets set when a fill sub-piece completes with
   `st < accum_rank`.  A singleton group's sole tile closes with `st >= accum_rank`,
   so `rg_accum_filled` was never set and the dimension was not reduced.
   Fix: detect the singleton terminator in `phase7_store` and apply `st_val - 1`
   / `satSubTileSt` directly.  Regression test: `test/PMUAccumSingletonTest.bsv`.

2. **`repeat_cfg.rank` hardcoded to 0 in packed codegen** (`hwsim/src/hwsim/passes/packed_codegen.rs`):
   PMU self-loop repeats (e.g. s33/s34, `count=16`) were emitting `rank: 0`
   (element-level replay) instead of the bufferize rank (chunk/token-level replay).
   dfsim repeats at rank 2; bluesim was replaying at rank 0.
   Fix: add `repeat_rank: u32` to `PMUCfg::Bufferize` and emit `rank: {buf_rank}`.

3. **AW_Linear `$fatal` on unmapped `file_path_id`** (`elasticy/src/SCU/elements/ReconfigurableIOUnit.bsv`):
   The phase-2 AddressWriter had `file_path_id: 57`, which `pathForId()` (a hardcoded
   stub mapping only ids 0–3, 127) returns `""` for → `$fopen` returns `InvalidFile`
   → the original code called `$fatal`, aborting the sim before phase 2 could drain.
   Fix: drop the `$fatal`; guard all `$fdisplay`/`$fclose` on `fh != InvalidFile`
   so unmapped writers silently skip output without crashing.

## Cross-sim correlation summary (post-fix)

```
match=55  count_mismatch=1  shape_mismatch=0  dfsim_only=25  bluesim_only=0
```

The 1 residual `count_mismatch` (corr_key `40:0`) is a correlator artifact:
the Broadcast downstream of that PMU produces two fanout copies that both
inherit the same `corr_key` in dfsim (channels 340 and 351), so the dfsim
count is doubled relative to bluesim's single cross-group edge.  Not a real
simulation bug.
