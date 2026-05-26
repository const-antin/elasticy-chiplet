# Integration tests

## Smaller Mixtral MoE (timeshare / config time-multiplexing)

| Test | Tiling | Legacy name |
|------|--------|-------------|
| `test_static_tile_timeshare_moe` | Static `tile_N=32`, `tile_F=64` | `test_gemm_revet_sweep` |
| `test_dynamic_tile_timeshare_moe` | Dynamic `round_N=16`, `tile_F=64` | `test_gemm_dyn_tile` |

**run_flow** (dynamic tiling, same graph as legacy `test_gemm_dyn_tile`):

```bash
python3.11 scripts/run_flow.py test_elasticy_timeshare_mixtral -cda
python3.11 scripts/run_flow.py test_elasticy_timeshare_mixtral -cda --dfsim-real-hex  # load SelectGen + tensor .npy into dfsim
python3.11 scripts/run_flow.py smaller_mixtral_moe_static -cda   # static tile_N=32
python3.11 scripts/run_flow.py smaller_mixtral_moe_dynamic -cda  # dynamic round_N=16
```

Graph builders: `example/programs/_mixtral_timeshare_common.py` → `step_tl/timeshare_mem_bound/`.

```bash
# Fast: build graph.pb only (default)
pytest tests/test_smaller_mixtral_timeshare.py -s

# Full hwsim export (graph_32.pb / graph_dyn_tile.pb + .hex) — slow
pytest tests/test_smaller_mixtral_timeshare.py -s --mixtral-hw-serialize
```

Expert routing NPZ is auto-discovered (default: `iter_008_layer_010`, batch 64) under
`step_tl/dyn_tiling/expert_routing/mixtral_b64/` and related paths. Override with
`EXPERT_ROUTING_NPZ=/path/to/file.npz`. If nothing is found, tests fall back to
synthetic routing with batch 32.

Packaging artifacts (legacy `gen_elasticy_data.sh` flow): run hw_serialize tests from `step_tl/`, then `source gen_elasticy_data.sh` with `tile=32` or `tile=dyn_tile`.
