
# Generating static cases (`tests/test_elasticy_mixtral_b64.py::test_gemm_revet_sweep`)
1. Set the `tile_Ns` to the static tile size you want to use. 

2. Call the `run_ws_tile_mn_mk_revet` with `"hw_serialize"`.
```
(
    off_chip_traffic,
    on_chip_requirement,
    cycles,
    duration_s,
    unit_expert_on_chip,
) = run_ws_tile_mn_mk_revet(
    tile_N,
    tile_F,
    input_tensor,
    expert_indices,
    model_config,
    "hw_serialize",  # "full", "timing", "serialize", "hw_serialize"
    False,
    mock_bf16,
    # logging=f"expert_par_gemm_n{tile_N}_f{tile_F}",
)
```

3. Run
```bash
# conda activate pytorch-step
# export PYTHONPATH=$(pwd)/src:$(pwd)/src/step_py:$(pwd)/src/sim:$(pwd)/src/proto:PYTHONPATH 
pytest tests/test_elasticy_mixtral_b64.py::test_gemm_revet_sweep -s
```

4. This produces the necessary files. This can be gathered to a folder using:
```
source gen_elasticy_data.sh
```

4. (Optional) To run the timing simulation on the Rust simulator, set the argument for `run_ws_tile_mn_mk_revet` as `"timing"` instead of `"hw_serialize"` and run the test.


# Generating dynamic cases (`tests/test_elasticy_mixtral_b64.py::test_gemm_dyn_tile`)

