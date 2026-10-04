Captured qualification for existing issue #100 / PR #101. This is a separate 128-head capacity/lowering fix, not evidence for either off-chip patch.

Additional preserved native qualification for existing issue #100 / PR #101:

The actual Bluesim 128-head test exercises 128 row heads and two column chunks: all 512 numerically indexed tiles match payload and stop tokens, periodic output holds exercise backpressure, and the standalone End is received strictly after tile512 (cycle2824). Result: PASSED, zero mismatches. This is a focused operator regression; it does not establish full attention completion or synthesized area/timing.

Source: commit a3fd2125c3460231fe6118e63011252a46712c57 (integration counterpart c6754771). Test elasticy/test/PMUParallel128HeadsTest.bsv; Parameters.bsv SHA256 changes 1bcbda1a7b5f174c3f39f8a405cf0411125bda9ee3bc66d40b878472291ab422 → cef4ac2fb78f07694d663dcd6d76ea4d51f0f706cef16f9e5b64d2e6973cad72. MAX_PARALLEL_HEADS32→128 matches the existing128entry matrix headtable; lowering and validator reject unsupported cases instead of emitting invalid scalar fallback.

Captured executable: elasticy/build/pmu128-heads/bin/mkPMUParallel128HeadsTest_b_sim; SIM_SCALAR_BITS=4, C++O0, BSC parallel link2. The preserved Mac run used DYLD_INSERT_LIBRARIES=./dpi/stackfix.dylib LD_LIBRARY_PATH=. The complete generated BSC/link/run commands are in attention-pmu128-build.log. A portable rebuild from that committed source uses TOPFILE=test/PMUParallel128HeadsTest.bsv, TOPMODULE=mkPMUParallel128HeadsTest, BUILD_ROOT=build/pmu128-heads, BSC_DEFS=-D SIM_SCALAR_BITS=4 with make b_compile/b_link then the produced binary. This suggested portable invocation has not been freshly rerun in this publication pass.

Actual captured evidence:
- attention-pmu128-confirm.log SHA256 af635acb6c5e0037081cf7c79ec69e078fec91ec696ff42fe3db4a0c305e4508
- attention-pmu128-build.log SHA256 9d8855d36038cd7c5ac0f446c14f42a0bc01af3a03cd2ac41b0f512a7ae9f282

Captured result tail:

```text
[cc 2824] OUT: STANDALONE END TOKEN (after 512 tiles so far)
Tiles received: 512 / 512
Failures:       0
End token seen: 1, after tile count 512 (expect 512)
PASSED
```

Rebuild from the existing PR branch:

```sh
make -C elasticy TOPFILE=test/PMUParallel128HeadsTest.bsv TOPMODULE=mkPMUParallel128HeadsTest BUILD_ROOT=build/pmu128-heads BSC_DEFS="-D SIM_SCALAR_BITS=4" NPROC=2 BSC_LINK_FLAGS="-parallel-sim-link 2 -Xc++ -O0" b_compile b_link
elasticy/build/pmu128-heads/bin/mkPMUParallel128HeadsTest_b_sim
``` No new native run or main-branch qualification is claimed. Later full-attention score-mask Add stop mismatch is a separate unresolved boundary issue.
