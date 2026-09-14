# 2x2 Fabric Benchmark Results

Cycle-count comparison of context-switched (ctx1, ctx2) vs fused kernel execution
on a 2x2 CGRA fabric. Each benchmark runs two back-to-back kernels and measures
the total cycles until the last output tile is printed.

## Results (2026-03-30)

| Benchmark | ctx1 | ctx2 | ctx1 + ctx2 | Fused | Speedup |
|---|---:|---:|---:|---:|---:|
| lin_over_lin | 2595 | 2595 | 5190 | 4954 | **1.05x** |
| lin_lin_over_lin_lin | 629 | 629 | 1258 | 1018 | **1.24x** |
| lin_square_over_lin_lin | 2694 | 1592 | 4286 | 4039 | **1.06x** |

**Speedup** = (ctx1 + ctx2) / fused — how much faster fused execution is compared
to running the two kernels individually back-to-back.

### Key observations

- All three benchmarks show fused execution is faster than sequential context switching.
- `lin_lin_over_lin_lin` benefits the most (**1.24x**) since its individual kernels
  are very short (629 cycles each), so the context-switch overhead is proportionally
  larger.
- `lin_over_lin` and `lin_square_over_lin_lin` show modest ~5-6% improvements; the
  kernels are longer so the fixed context-switch cost is amortised.
- `ctx1` and `ctx2` produce identical cycle counts when the two constituent kernels
  are symmetric (`lin_over_lin`, `lin_lin_over_lin_lin`). They differ for
  `lin_square_over_lin_lin` because the two kernels have different compute shapes.

## Reproducing

```bash
cd benchmark_par_small_2x2_fabric/results
./run_benchmarks.sh            # default 5-min timeout per simulation
./run_benchmarks.sh --timeout 600  # custom timeout in seconds
```

Results are written to `results.csv` and printed to stdout.

Open `benchmark_results.html` in a browser for an interactive chart.

## Files

```
results/
├── README.md               # this file
├── results.csv              # machine-readable results
├── run_benchmarks.sh        # script to reproduce all benchmarks
└── benchmark_results.html   # interactive chart (Chart.js)
```
