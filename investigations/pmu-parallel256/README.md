# 256 parallel heads: review and reproduction

This patch raises the ordinary and cache PMU parallel-head table limit from
128 to 256. Configuration fields and traversal counters use sixteen bits,
while table indices use the width derived from `MAX_HEADS`. Rust configuration,
code generation, and validation use the same limit and checked conversions.
The main-based patch does not include the separate Mamba column-gather lowerer.

The table expansion adds 512 `VPStorageLoc` metadata registers relative to this
main base. Payload SRAM capacity is unchanged. Invalid zero dimensions and
products above 256 remain rejected; spilling retains its existing semantics.
Configuration streams must be regenerated for this wider ABI.

## Evidence scope

The included logs and execution receipts are actual isolated **integrated**
diagnostic results. They are not executions of this main-based port.

* Ordinary: observed exit zero, 4,096 independently checked physical origins
  and stop tokens, one data End, one reference End, backing traffic, output
  backpressure, and 256 quiet cycles.
* Cache: observed exit zero, 4,096 origins and stops, one data End and reference
  End, real L1/L2 backing traffic (1,536 requests and responses), credit/output
  holds, and 256 quiet cycles. Stored logical `t_st` is zero in this fixture;
  no whole-model logical-tag or numerical claim follows from it.

`evidence/hardware-source-relationship.json` records the exact integrated
before/candidate/donor hashes. `tested-integrated-hardware.patch` preserves
that tested delta. The root diagnostic review files independently bind the
raw logs and exits. The main base is
`c663acdb39d86dfcb24ba2d4dbbfe1211a49cb26`.

**Main native compilation and execution remain pending.** Final combined
current-source hardware qualification and workload execution are also pending.
STeP supplies workload numerics; this diagnostic checks shape, physical origin,
tokens, End, traffic, and drain only.

## Reparse preserved ordinary evidence

```sh
python3 investigations/pmu-parallel256/verify_native.py \
  investigations/pmu-parallel256/evidence/ordinary-native.log --observed-exit 0
python3 -m pytest -q tests/test_validate_parallel_heads.py \
  tests/test_pmu_parallel256_evidence.py
```

The parser requires an actual integer zero exit in addition to checking all
4,096 records. A Bluesim `$finish` exit zero alone is insufficient.

## Fresh main ordinary diagnostic (not yet executed)

With BSC, bluetcl, and a C++ compiler available, from the repository root:

```sh
make -C elasticy TOPFILE=test/PMUParallel256HeadsTest.bsv \
  TOPMODULE=mkPMUParallel256HeadsTest BUILD_ROOT=/tmp/pmu256-build NPROC=1 \
  BSC_DEFS='-D SIM_SCALAR_BITS=4 -D DAM_RUNTIME_KNOBS' \
  BDPI=1 BDPI_SRCS=test/pmu_test_runtime_knobs.c \
  BSC_LINK_FLAGS='-parallel-sim-link 1 -Xc++ -O0 -Xc++ -fbracket-depth=4096' \
  b_compile_mono b_link
/tmp/pmu256-build/bin/mkPMUParallel256HeadsTest_b_sim > /tmp/pmu256-native.log 2>&1
rc=$?
python3 investigations/pmu-parallel256/verify_native.py \
  /tmp/pmu256-native.log --observed-exit "$rc"
```

Keep the actual compiler/runtime identities, source closure, commands, native
exit receipt, and raw log for fresh qualification. On shared hosts coordinate
compiler and native admission separately; these manual commands do not provide
a shared resource scheduler. The BDPI helper supplies the ordinary unrestricted
runtime defaults, and `DAM_RUNTIME_KNOBS` is required to initialize that contract.
