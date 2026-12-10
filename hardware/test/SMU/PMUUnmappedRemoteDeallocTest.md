# Unmapped remote deallocation must not release set zero

`process_staged_dealloc` used `resolveA(vp)`, whose fallback for an absent
mapping is an all-zero `VPMapping`: on-chip set zero. An unmapped remote
release could therefore free physical set zero while another VP owned it.
The next allocation could alias that live page; completed neighbor stores
then hit `duplicate neighbor eviction membership` after corrupting payloads.

The regression fills all 128 physical pages through the public neighbor
interface, sends a release for in-range but unallocated VP 1000, and requires
that no extra physical lease be offered. It also reads the first live page
back and checks its payload, metadata and chain termination.

```sh
make -C elasticy TOPFILE=test/SMU/PMUUnmappedRemoteDeallocTest.bsv \
  TOPMODULE=mkPMUUnmappedRemoteDeallocTest \
  BUILD_ROOT=/tmp/pmu-unmapped-dealloc \
  'BSC_DEFS=-D SIM_SCALAR_BITS=1' NPROC=2 \
  'BSC_LINK_FLAGS=-parallel-sim-link 2 -Xc++ -O0' b_compile b_link
/tmp/pmu-unmapped-dealloc/bin/mkPMUUnmappedRemoteDeallocTest_b_sim
```

On macOS the build used `CXX=/opt/homebrew/opt/llvm/bin/clang++`.
Baseline b74518b4 fails in about 0.24 seconds after compilation:

```text
HOSTED_POOL allocated=128
[33280] VPFreeList DOUBLE-FREE ignored: vp=1000
BAD EXTRA GRANT vp=129
FAIL unmapped release freed a live physical page
```

Success requires `PASS: unmapped remote release preserves capacity and live
page data` and no failure/assertion text. Bluesim can exit zero on `$fatal`.

The fix requires a valid VP mapping before freeing physical storage or queuing
VP retirement, matching the local acknowledgment retirement path. It leaves
valid deallocation, eviction membership assertions, and spilling enabled.
This is an unmapped-release guard; it does not introduce generation tags or
solve a stale release arriving after the same VP has been reallocated.

In the full attention diagnostic, node 8's embedded PMU 3 has a consistent
rank-3 list with physical set 0 owned by VP 128. Its log reports a duplicate
VP 121 free earlier. The captured mapping for VP 121 changes from invalid to
on-chip set 0 while VP 128 still owns set 0. The next neighbor insertion for
VP 121 triggers the assertion. The full benchmark must be replayed on the fix
before claiming attention completion or performance.

Verification of the guarded implementation: the new regression passes, and
`run_pmu_remote_regrant.py` passes its ordinary, bounded and singleton cases.
These establish the targeted safety property and normal lease reuse; they do
not establish full attention completion.
