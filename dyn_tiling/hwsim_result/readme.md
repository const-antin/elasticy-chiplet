| Model             | tiling| Folder (Has Date Info)                                | batch | Functional Correctness | parsing & downtiling| test |
|---|---|---|---|---|---|---|
| SmallerMixtral    | dyn   |`dyn_tiling/hwsim_result/20251103/small_mixtral_b64_dyn/` | 64    | ✅ | ✅        | `dyn_tiling/test_mixtral_sweep_hwsim_b64.py::test_gemm_dyn_tile` |
| SmallerMixtral    | 16    |`dyn_tiling/hwsim_result/20251103/small_mixtral_b64/` | 64    | ✅ |         | `dyn_tiling/test_mixtral_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| SmallerMixtral    | 64    |`dyn_tiling/hwsim_result/20251103/small_mixtral_b64/` | 64    |     |         | `dyn_tiling/test_mixtral_sweep_hwsim_b64.py::test_gemm_revet_sweep` |
| SmallerMixtral    |       |                                                | 1024  |       |           | `dyn_tiling/test_mixtral_sweep_hwsim_b1024.py` |
| Mixtral8x7b       |       |                                               | 64    |       |           | `dyn_tiling/test_mixtral_sweep_hwsim_b64.py` |
| Mixtral8x7b       |       |                                                | 1024  |       |           | `dyn_tiling/test_mixtral_sweep_hwsim_b1024.py` |
| SmallerQwen30b    |       |                                                | 64    |       |           | `dyn_tiling/test_qwen_sweep_hwsim_b64.py` |
| SmallerQwen30b    |       |                                                | 1024  |       |           | `dyn_tiling/test_qwen_sweep_hwsim_b1024.py` |
| Qwen30b           |       |                                                | 64    |       |           | `dyn_tiling/test_qwen_sweep_hwsim_b64.py` |
| Qwen30b           |       |                                                | 1024  |       |           | `dyn_tiling/test_qwen_sweep_hwsim_b1024.py` |