# DFlash flattened lane operand contracts

Updated data Parallelize parsing removes automatic PromoteOuter/lookahead and clips the outer closure. Explicit reassembly remains intact. The original TP4/AP2 intermediate-MLP DFlash graph first failed strict BinaryMap at node 121, q_projection normalization: Q stop 4 versus independent repeated q_norm stop 5.

The model now explicitly clips only independent operands that join the flattened Q/attention paths. Q normalization and rotary coefficients are clipped when the actual Q GEMM degree exceeds 1; the attention residual and inherited post-normalization/intermediate-MLP coefficients match that flattened contract. Ordinary nonparallel rolled graphs retain their original framing and contain no new clips. No shared compiler normalization or automatic PromoteOuter was added; shapes, payload, inner stop tags and tile stop tags are preserved.

Q-only trial passed normalization then failed the attention residual at node 218 (5 versus 4). The completed normalization passes strict actual published-dimension graph simulation in 161152 cycles and all 8 native numerical checkpoints in 185658 heuristic cycles. These are distinct timing models, not hardware timing. Checkpoint maximum absolute errors range 2.53e-7 to7.87e-6 and all declared tolerances pass.

Focused regression 2/2 PASS checks zero clips in ordinary nonparallel graph, 18 authored shape-preserving clips in a small TP4/AP2 intermediate graph, and numerical results. Failed trials and exact JSON/source/graph hashes are retained at `artifacts/parallelize-flattening/dflash-closure-normalized2/validation.json` and adjacent logs.

Commands: use local compatible `artifacts/step-perf-softplus/python` extension and initialized integration step_tl on PYTHONPATH; `MODEL_COMPUTE_TIMING=tile python3.11 investigations/dflash-layer/validate.py --dtype float32 --schedule rolled-staged --tensor-parallel 4 --attention-parallel 2 --mlp-partition intermediate --out artifacts/parallelize-flattening/dflash-closure-normalized2` (separate flag/value tokens). Strict check: `HWSIM_DF_SIM_TIMEOUT_SECS=40 hwsim/target/release/pnr --pb artifacts/parallelize-flattening/dflash-closure-normalized2/layer.pb --dfsim-only --out-dir /tmp/dflash-flat-validation`. Tests: `python3.11 -m pytest -q investigations/dflash-layer/test_flattened_closure.py`.

Corrected graph sent to profile_build_time for placement using restored boundary absorption predicates. No new placement or hardware completion claim yet. Production sources and BSV untouched.
