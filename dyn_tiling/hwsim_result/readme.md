# Smaller MoE implementations for quick testing

## SmallerMixtral (8x scaled down version) (batch = 64 & 1024)
### When to use
* For quick testing with sevral nodes
* For quick testing to see the memory savings with dynamic tiling
* To see a larger on-chip memory and off-chip traffic savings use batch = 1024 (but this will take a bit longer than batch 64).

### Configurations
| tiling| batch | Folder                                 | Functional Correctness | parsing & downtiling| packing | test file |
|---|---|---|---|---|---|---|
| dyn | 64   |`dyn_tiling/hwsim_result/small_mixtral/small_mixtral_b64_dyn/`         |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b64.py::test_gemm_dyn_tile` |
| 16  | 64   |`dyn_tiling/hwsim_result/small_mixtral/small_mixtral_b64_static16/`    |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| 64  | 64   |`dyn_tiling/hwsim_result/small_mixtral/small_mixtral_b64_static64/`    |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| dyn | 1024 |`dyn_tiling/hwsim_result/small_mixtral/small_mixtral_b1024_dyn/`       |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b1024.py::test_gemm_dyn_tile`|
| 256  | 1024 |`dyn_tiling/hwsim_result/small_mixtral/small_mixtral_b1024_static256/`  |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b1024.py::test_gemm_revet_sweep`|
| 1024  | 1024 |`dyn_tiling/hwsim_result/small_mixtral/small_mixtral_b1024_static1024/`|✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b1024.py::test_gemm_revet_sweep` |

## SmallerQwen30b (16x scaled down version) (batch = 64 & 1024)
### When to use
* To test examples with a lot of branches (128 experts)
    * Due to the large number of experts the area saving will be larger in these models.
* To see a larger on-chip memory and off-chip traffic savings use batch = 1024 (but this will take a bit longer than batch 64).

### Configurations
| tiling| batch | Folder                                 | Functional Correctness | parsing & downtiling| packing | test file |
|---|---|---|---|---|---|---|
| dyn | 64   |`dyn_tiling/hwsim_result/small_qwen/small_qwen_b64_dyn/`         | | | |`dyn_tiling/test_qwen_sweep_hwsim_b64.py::test_gemm_dyn_tile` |
| 16  | 64   |`dyn_tiling/hwsim_result/small_qwen/small_qwen_b64_static16/`    | | | |`dyn_tiling/test_qwen_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| 64  | 64   |`dyn_tiling/hwsim_result/small_qwen/small_qwen_b64_static64/`    | | |  |`dyn_tiling/test_qwen_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| dyn | 1024 |`dyn_tiling/hwsim_result/small_qwen/small_qwen_b1024_dyn/`       | | | |`dyn_tiling/test_qwen_sweep_hwsim_b1024.py::test_gemm_dyn_tile`|
| 256  | 1024 |`dyn_tiling/hwsim_result/small_qwen/small_qwen_b1024_static256/`  | | | |`dyn_tiling/test_qwen_sweep_hwsim_b1024.py::test_gemm_revet_sweep`|
| 1024  | 1024 |`dyn_tiling/hwsim_result/small_qwen/small_qwen_b1024_static1024/`| | | |`dyn_tiling/test_qwen_sweep_hwsim_b1024.py::test_gemm_revet_sweep` |


---

# Full MoE implementations for evaluation
## Mixtral8x7b (batch = 64 & 1024)
### Configurations
| tiling| batch | Folder (Has Date Info)                                | Functional Correctness | parsing & downtiling| packing | test file |
|---|---|---|---|---|---|---|
| dyn | 64   |`dyn_tiling/hwsim_result/mixtral/mixtral_b64_dyn/`         |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b64.py::test_gemm_dyn_tile` |
| 16  | 64   |`dyn_tiling/hwsim_result/mixtral/mixtral_b64_static16/`    |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| 64  | 64   |`dyn_tiling/hwsim_result/mixtral/mixtral_b64_static64/`    |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| dyn | 1024 |`dyn_tiling/hwsim_result/mixtral/mixtral_b1024_dyn/`       |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b1024.py::test_gemm_dyn_tile`|
| 256  | 1024 |`dyn_tiling/hwsim_result/mixtral/mixtral_b1024_static256/`  |✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b1024.py::test_gemm_revet_sweep`|
| 1024  | 1024 |`dyn_tiling/hwsim_result/mixtral/mixtral_b1024_static1024/`|✅|✅|✅|`dyn_tiling/test_mixtral_sweep_hwsim_b1024.py::test_gemm_revet_sweep` |

## Qwen30b

### Configurations
| tiling| batch | Folder                                 | Functional Correctness | parsing & downtiling| packing | test file |
|---|---|---|---|---|---|---|
| dyn | 64   |`dyn_tiling/hwsim_result/qwen/qwen_b64_dyn/`         | | | |`dyn_tiling/test_qwen_sweep_hwsim_b64.py::test_gemm_dyn_tile` |
| 16  | 64   |`dyn_tiling/hwsim_result/qwen/qwen_b64_static16/`    | | | |`dyn_tiling/test_qwen_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| 64  | 64   |`dyn_tiling/hwsim_result/qwen/qwen_b64_static64/`    | | |  |`dyn_tiling/test_qwen_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| dyn | 1024 |`dyn_tiling/hwsim_result/qwen/qwen_b1024_dyn/`       | | | |`dyn_tiling/test_qwen_sweep_hwsim_b1024.py::test_gemm_dyn_tile`|
| 256  | 1024 |`dyn_tiling/hwsim_result/qwen/qwen_b1024_static256/`  | | | |`dyn_tiling/test_qwen_sweep_hwsim_b1024.py::test_gemm_revet_sweep`|
| 1024  | 1024 |`dyn_tiling/hwsim_result/qwen/qwen_b1024_static1024/`| | | |`dyn_tiling/test_qwen_sweep_hwsim_b1024.py::test_gemm_revet_sweep` |
