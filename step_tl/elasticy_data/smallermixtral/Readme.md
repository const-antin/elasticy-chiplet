# Mixtral (Static tile, Configuration time-multiplexing (1 region))
`tests/test_elasticy_timeshare_mixtral.py`

1. Set the `tile_Ns` to the static tile size you want to use. 

2. Call the `run_ws_tile_mn_mk_revet` with `"hw_serialize"`.
    ```python
    (
        off_chip_traffic,
        on_chip_requirement,
        cycles,
        duration_s,
        per_expert_accum_unit_on_chip,
        expert_region_unit_on_chip,
        allocated_comp_flops,
    ) = run_timeshare_mn_mk_gemm_reshape_fixed_fanout_revet(
        tile_N=tile_N,
        tile_F=tile_F,
        input_tensor=input_tensor,
        expert_indices=expert_indices,
        model_config=model_config,
        simulate_rust="hw_serialize",  # "full", "timing", "serialize", "hw_serialize"
        gold_check=False,
        save_graph=True,
        n_par_region=n_par_region,
        flops=unit_flops,
        flops_for_weighted_sum=flops_for_weighted_sum,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        # logging=f"expert_par_gemm_n{tile_N}_f{tile_F}",
    )
    ```

3. Run
```bash
# conda activate pytorch-step
# export PYTHONPATH=$(pwd)/src:$(pwd)/src/step_py:$(pwd)/src/sim:$(pwd)/src/proto:PYTHONPATH 
pytest tests/test_elasticy_timeshare_mixtral.py::test_gemm_revet_sweep -s
```

4. This produces the necessary files. This can be gathered to a folder using the following command. Set the `tile` variable depending on the tile size you used.
```
source gen_elasticy_data.sh
```

4. (Optional) To run the timing simulation on the Rust simulator, set the argument for `run_ws_tile_mn_mk_revet` as `"timing"` instead of `"hw_serialize"` and run the test.



# Mixtral (Dynamic tile, Configuration time-multiplexing (1 region))
(`tests/test_elasticy_timeshare_mixtral.py::test_gemm_dyn_tile`)


1. Set the `round_N` to the static tile size you want to use. 

2. Call the `run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile` with `"hw_serialize"`.
    ```python
    (
        off_chip_traffic,
        on_chip_requirement,
        cycles,
        duration_s,
        per_expert_accum_unit_on_chip,
        expert_region_unit_on_chip,
        allocated_comp_flops,
    ) = run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile(
        round_N=round_N,
        tile_F=tile_F,
        input_tensor=input_tensor,
        expert_indices=expert_indices,
        model_config=model_config,
        simulate_rust="hw_serialize",
        gold_check=False,
        save_graph=True,
        n_par_region=n_par_region,
        flops=unit_flops,
        flops_for_weighted_sum=flops_for_weighted_sum,
        par_dispatch=par_dispatch,
        mock_bf16=mock_bf16,
        # logging=f"expert_par_gemm_n{tile_N}_f{tile_F}",
    )
    ```

3. Run
```bash
# conda activate pytorch-step
# export PYTHONPATH=$(pwd)/src:$(pwd)/src/step_py:$(pwd)/src/sim:$(pwd)/src/proto:PYTHONPATH 
pytest tests/test_elasticy_timeshare_mixtral.py::test_gemm_dyn_tile -s
```

4. This produces the necessary files. This can be gathered to a folder using the following command. Set the `tile` variable depending on the tile size you used. For dynamic tiling, use `tile='dyn_tile'`.
```
source gen_elasticy_data.sh
```

4. (Optional) To run the timing simulation on the Rust simulator, set the argument for `run_timeshare_mn_mk_gemm_reshape_fixed_fanout_dyn_tile` as `"timing"` instead of `"hw_serialize"` and run the test.


# Others
## Mixtral (static tiling (w/o Configuration time-multiplexing))
(`tests/test_elasticy_mixtral_b64.py::test_gemm_revet_sweep`)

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


