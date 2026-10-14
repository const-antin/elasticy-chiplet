# Streaming-mask correction checkpoint

The original 128K sweep is diagnostic, not a completed accepted sweep.
The 4×4 runs at bandwidth 1, 1/2, and 1/4 completed hardware in 91,606,
91,648, and 92,814 cycles respectively, but each failed the attention audit:
648 tiles spilled and 648 reloaded. These are not passing results.

The compiler inserted a rank-1 mask replay Bufferize for [1,16] to [8,16]
broadcast, despite both operands fitting one physical tile row. The generated
mask stream had no intermediate tensor stops, causing the buffer to retain
all 4,096 mask tiles. On chiplet 15, PMU (11,2), group 739, these occupied
1,024 local, 2,424 neighbor, and 648 off-chip tiles. All 4,096 input tiles
arrived from cycles 2,303 through 11,168; only the last carried the final stop.

The correction keeps the elementwise map directly when physical row count
is one. It preserves stop-token source and leaves multi-row replay intact.
The complete source file and tracked patch are saved alongside build/test logs.
All 22 downtiler tests passed, including two added broadcast regression tests.
The release pnr compiler built successfully. Corrected full-layer hardware
completion and zero-spill validation are still pending; these tests do not
constitute numerical or hardware timing validation.

Do not merge original and corrected workloads into one performance table.
The corrected workload directories are:
- example/out/neighbor_sweep_128k_g2_streaming_masks
- example/out/neighbor_sweep_128k_g4_streaming_masks
- example/out/neighbor_sweep_128k_g8_streaming_masks

At this checkpoint 4×4 placement is running. No revised timing is claimed.
The 20-connections-per-physical-link bound and regular PMU hardware remain
unchanged. The original trace analysis remains replayable independently in
../saved_read1_delay_analysis; its measured timing is valid for that program,
but zero spill at 8×8 does not prove context-independent mask storage.
