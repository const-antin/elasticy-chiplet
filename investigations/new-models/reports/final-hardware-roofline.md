# Final hardware timing and roofline accounting

These are the completed single-layer, batch-one programs: Mamba length16, hidden768,
inner1536, state16, delta rank48; DFlash draft16/context64, hidden2560,
32 query/8 KV heads of width128, MLP9728. Scalar width1, tile16×16,
16 MMU groups. No clock frequency is assumed.

| Program | Hardware execution cycles | Source read tiles | Read roof fraction | GEMM peak, production work | GEMM peak, including diagnostics |
|---|---:|---:|---:|---:|---:|
| Mamba | 14,061 | 15,477 | 55.04% | 7.39% | 7.47% |
| DFlash | 390,310 | 395,650 | 50.68% | 7.82% | 7.84% |

The read roof is two tiles/cycle; writes independently allow one tile/cycle.
The compute roof is 16×8192 = 131,072 GEMM FLOPs/cycle, counting a multiply-add as
2 FLOPs. The ratios above are `reads/(2*cycles)` and `GEMM_tiles/(16*cycles)`.
They use official execution cycles, excluding initial configuration.
Global completion occurs at cycles14,387 and390,541 respectively.
The memory roof is the limiting aggregate roof for these graph counts; Mamba's
phase-summed floor is7,779.5cycles versus aggregate7,738.5. DFlash aggregate
floor is197,825cycles (197,905 with diagnostic phase overhead).

## What is measured and what is inferred

The hardware replay uses mocked tensor reads/writes. It verifies hardware control,
flow, completion and timing with the configured shared credit pool; separate native
runs verify numerical outputs. The table estimates scheduled GEMM utilization and
source payload bandwidth from graph counts and measured cycles. It is **not a
measurement of executed numerical FLOPs, DRAM transactions, or total PMU traffic**.
Spill traffic and on-chip transport are not included in these source counts.

Both exact selected `dfsim_reader_hex_plan.json` files independently sum to the
read counts above. Rebuilding the selected frontend graphs and applying
`tiny_roofline.roofline` reproduces those counts. Including diagnostic branches
leaves reads unchanged. Production/diagnostic GEMM counts are16,624/16,816 for
Mamba and488,128/489,728 for DFlash. Output tile counts are48/432 and160/1,696.
Mapped GEMMs include padding and layout GEMMs, not just useful model algebra.
The complete per-phase accounting is in `final-hardware-roofline.json`.

At512bytes per BF16-equivalent tile, mapped production arithmetic intensities are
17.13 and19.73 FLOP/byte (read+write), versus a read-only ridge at128FLOP/byte.
Including diagnostics gives16.91 and19.72FLOP/byte. Physical BF16-equivalent
payload units must not be confused with the float32 native numerical fixtures:
expressing the same element traffic as float32 doubles bytes and halves intensity.
The tile-per-cycle fractions do not change with that bookkeeping conversion.

## Fully fused uniqueness lower bound (different denominator)

Loading every parameter and external input once and writing only final output
requires at least:

| Program | Parameters | Input elements | Output elements | BF16-equivalent bytes | Unique-read floor cycles |
|---|---:|---:|---:|---:|---:|
| Mamba |3,771,648|12,288|12,288|7,592,448|7,390.5|
| DFlash |100,930,816|204,800|40,960|202,353,152|197,530.5|

These are compact optimistic bounds: no intermediate traffic, no repeated loads,
no layout constants/padding, zero initial Mamba state and no persistent DFlash KV
cache. They correspond to52.56%/50.61% of their unique-read roof at the measured
cycles. They are **not** the mapped read fractions in the first table.
Dominant useful matrix FLOPs are119,537,664 and3,921,674,240; excluding nonlinear,
normalization, convolution/state-update and softmax scalar costs gives respective
fused intensities15.74 and19.38FLOP/byte. These are explicitly matrix-only useful
work estimates, not exact all-operator FLOP totals.

Mamba formula: `2*16*(768*2*1536 +1536*(48+2*16)+48*1536+1536*768)`.
DFlash formula: `2*16*(2560*4096+4096*2560+3*2560*9728)
+4*80*2560*1024+4*32*16*80*128`.

## Final Mamba configuration audit

Graph SHA256 `fe439179710cba34956ae74205e300d800c0e992e7ee910da9cb9a5ac2805e15`;
PackedConfigs SHA256 `afc152c557818e02415548a90e43daedb89d409c4f1d908d742f1711432c5c53`.
Independent final check confirms17 rank15 barriers, each count1/no promotion with
closed internal reference feedback. Their exact strict-trace volumes are four48,
eleven96 and two1tile streams, each one End. Maximum is12 of128 physical sets.
Group314 is the embedded-MMU barrier at(1,5), SID2, only pmu1 enabled; its sole
physical target is data, not a phantom reference loop. Seven passthrough configs
have repeat0 and internal/disabled reference ports. The additional reconvergence
FIFO is among the four rank1,size_hint24 shard FIFOs; total96tile branch slack.
This configuration passes the full hardware replay; see
`mamba-reconvergence-hardware.md` and the exact audit JSON files under
`artifacts/parallelize-flattening/reconvergence-fifo/strict-volume-audit/`.

## Recount command

Initialize the checkout's submodules and install its Python dependencies. In an
activated Python environment, build the native extension from this same checkout
(requires Python 3.11 dependencies, Rust, `protoc`, and populated Cargo dependency
caches for the repository's offline build script):

```sh
bash investigations/mamba-dit-semantics/build_simulator.sh
PYTHONPATH="$PWD/artifacts/step-perf-softplus/python:$PWD/step_tl/src:$PWD/step_tl/src/proto:$PWD/step_tl" MODEL_COMPUTE_TIMING=tile python3.11 investigations/new-models/tools/recount_final_roofline.py --output final-roofline-counts.json
```

The helper resolves its repository paths from its own location, so it can also
be invoked by absolute path from another directory. It builds frontend graphs
without running simulations. Omit `--output` to print JSON to stdout; there is
no implicit temporary-file write. `step_tl/src` and `step_tl/src/proto` are
resolved from this checkout, not an adjacent worktree. An existing native
extension installation can be used instead of rebuilding it.

The build script creates `artifacts/step-perf-softplus/python` locally; the command
does not require an archived binary. The original partial worktree borrowed
Python source modules from its adjacent integration worktree; a clean checkout
must initialize its own `step_tl` sources instead. The compact final emitted-config
audit is committed as `mamba-final-config-audit.json`.
