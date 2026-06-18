# Debugme — PMU deadlock on `PackedConfigs` (tiny_linear)

## Symptom

Running the `tiny_linear` packed-config program on the current version of elasticy,
the simulation makes progress and then **the memory units (PMUs) lock up / deadlock**
("lock to death"). The run never reaches the expected printer output.

## How to reproduce

Run both steps from the **elasticy repo root**. `LC_ALL=C LANG=C` is required to keep
`bsc`/bluesim locale-clean.

```sh
# 1) Build (lightning mode) the packed-config smoke encoder for the program.
#    This compiles + validates the generated config package PackedConfigs.bsv.
LC_ALL=C LANG=C make lightning \
    TOPFILE=../example/out/tiny_linear/hwsim/graph/PackedConfigs.bsv \
    TOPMODULE=mkPackedConfigsSmoke \
&& \
# 2) Build + run the heterogeneous system bluesim that consumes the configs.
LC_ALL=C LANG=C make b_sim \
    TOPFILE=src/System/ModernHeteroSystem.bsv \
    TOPMODULE=mkModernHeteroSystemTest b_sim &> tmp_2.txt
```

All simulation output (including the hang) lands in `tmp_2.txt`.

### Note on the config file path

`../example/out/tiny_linear/hwsim/graph/PackedConfigs.bsv` is a **generated artifact**
that lives in the `elasticy-integrated` parent repo's `example/out/` tree (not tracked
by this repo). For convenience and to make this branch self-contained, the exact copy of
that file used to capture this bug is vendored here at:

```
debug/PackedConfigs.bsv
```

If you don't have the `elasticy-integrated` checkout with a populated `example/out`,
point step 1 at the vendored copy instead:

```sh
LC_ALL=C LANG=C make lightning \
    TOPFILE=debug/PackedConfigs.bsv \
    TOPMODULE=mkPackedConfigsSmoke
```

## Expected behavior

The program is a tiny linear (parallelized GEMM) flow. When it runs correctly, each
**Printer** node prints its tensor with the shape:

```
[1, 4, 4, 4, 2, 2, 2, 1]
```

Instead, the PMUs deadlock before this output is produced.

## Topology (from PackedConfigs)

- `config_0`, `config_1` — IO (`AR_Linear`) + `Parallelize` (par_factor 2, 4x4 grid),
  feeding the PMU bufferizers.
- `config_2`..`config_5` — input PMU `Bufferize` nodes (rank 3/4, repeat count 2,
  `Linear_To_Blocked` parallel n=2 m=2), each with a `Printer`.
- `config_6`..`config_9` — the 2x2 systolic GEMM (`GemmNode`) tiles.
- `config_10`, `config_11` — currently **disabled** (`pmu1: tagged Invalid`), Printer only.
- `config_12`, `config_13` — output PMU `Bufferize` nodes (rank 2, `accum_rank` 3,
  `accum_reduces_t_st_level: True`); `config_13` also has a `Deparallelize`.
- `config_14` — IO (`AW_Linear`) sink.

## Debugging starting points

These are the most likely culprits given prior PMU lock-ups in this codebase
(see the project memory notes):

- **Token-loop / repeat deadlock** — `Bufferize` nodes here use `repeat_cfg`
  (count 2, `promotes: True`). A PMU whose token loop never closes will hang with the
  done signal never asserting.
- **Accum-PMU drain on reduced dims** — `config_12`/`config_13` use `accum_rank: 3`
  with `accum_reduces_t_st_level: True`. Singleton/reduced accum dims have previously
  failed to fill/drain (the BSV accum drain gated on `rg_accum_filled` may never fire),
  which can wedge the run.
- Cross-check the bluesim trace in `tmp_2.txt` for the last PMU state transition before
  the hang, and correlate with the dataflow sim if available.
