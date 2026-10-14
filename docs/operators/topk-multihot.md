# TOPK_MULTIHOT: dense tiles and simulation overrides

```python
UnaryMap(TopKMultihot(k=4, width=60))
UnaryMap(TopKMultihot(k=4, width=60, mock_file=123))
```

`mock_file` follows the existing numbered simulation input convention: `123`
reads `123.hex`. IDs are in `[0,512)`, including zero. Native STeP-Perf and Bluesim
resolve files relative to the simulation working directory; dfsim uses
`reader_hex_base_dir` when configured. Use a distinct file from score inputs. Mock hardware lowering currently requires
parallel factor 1; explicitly replicated operators need distinct file IDs.

Each record is a **64-digit hexadecimal multihot mask followed by LF**, most
significant digit first. Bit zero selects score zero. Supply one record per
logical vector, with exactly `k` set bits, all below `width`. Invalid data,
missing/exhausted files or invalid masks fail simulation. Dfsim and Bluesim also
reject unused records at End. Native STeP-Perf's generic map API has no End
callback, so it checks consumed records but cannot reject extras.

The simulator performs normal top-k with its normal latency, then substitutes
the file mask. Input consumption, output stalls, tags, IDs and End ordering are
preserved. Different expert choices can naturally change downstream congestion
and total model time. The annotation does not bypass the TopK computation.

Define `SYNTHESIS` when building hardware. All mock file I/O and replacement
storage are excluded; the physical opcode always returns the computed mask.
Annotation bits remain in the config but are ignored by synthesized hardware.

## Layout and hardware

Input shapes: static `[1,N]`, `1 <= N <= 256`, or dense row-major `[R,16]`,
`1 <= R <= 16`. Require `0 <= k <= width <= R*C <= 256`; omitted width uses all
entries. Other two-dimensional layouts are rejected.

The compiler inserts AccumRetile for logical rows, gathering up to sixteen low
physical BF16 rows into a dense 16x16 tile. The two subdivision ranks are removed.
Unused physical rows are masked before gathering; partial final rows are allowed
because scores beyond width are ignored. Already dense tiles only need their two
singleton subdivision ranks removed. The output is scalar multihot metadata and
requires no tensor unpacking.

TopK holds its input at the upstream commit interface until output acknowledgement.
It retains a **256-bit mask, a 9-bit counter and control state**, without copying
scores into local registers. A balanced 256-entry maximum tree (four combinational 64-way sections plus two comparison
levels) selects one winner per cycle, excluding prior winners. One start cycle
precedes `k` selection cycles; k=0 produces zero after start. Output stalls hold
the input and mask. Area and frequency have not been measured.

Hardware compares BF16, while native STeP-Perf compares Float32. BF16 ties choose
the lowest index; signed zeros tie and infinities work. Eligible NaNs fail dfsim
and assertion-enabled Bluesim; padding NaNs are ignored. Float32 quantization can
introduce ties. Real numerical hardware simulation requires `SIM_SCALAR_BITS=16`.
An explicit simulation-only mock file also permits compact timing payloads:
the operator executes the same start and `k` selection cycles, substitutes the
file mask, and skips BF16 NaN validation of the compact placeholder bits. Compact
payloads do not represent numerical score values. Without the mock annotation,
or with `SYNTHESIS` defined, the full BF16 tile requirement remains enforced.

Dfsim carries a full 4096-bit tile (up to 1024 hexadecimal digits). Selectors use
the low 256 bits. Partition, Reassemble, EagerMerge and scalar selector conversions preserve all
256 bits. Other operators retain their existing capacity limits.
Local interconnect connection-table sizing is unchanged.

UnaryMap's immediate is now 32 bits: width `[17:9]`, k `[8:0]`, mock-enable bit 27
and mock file ID `[26:18]`. Other immediate operations use the low 16 bits.
Regenerate configurations after this ABI change. The alternate Rust fabric
backend rejects TopK; dfsim and Bluespec implement it. Native STeP-Perf retains
its analytical score-inspection cost, rather than calibrated hardware cycles.

## Validation

- `python3 scripts/test_topk_step_lowering.py /path/to/hwsim-test-binary [output-dir]`:
  exports actual Python STeP programs (`LinearOffChipLoad → Flatten → UnaryMap →
  ConsumerContext`), loads them through the compiler's protobuf loader, downtiles,
  checks the single TopK hardware configuration and automatic packing, then runs
  dfsim with exported score data. Six cases cover 60-entry rows, padded 64-entry
  rows, 256-entry rows, dense 16x16 tiles, and row/dense mock selectors. Checks
  all 18 masks against PyTorch/file oracles, stop tags and End. Build the library
  test binary with `cargo test --release --locked --lib --no-run` in `hwsim`.
  This is pre-pack dfsim validation, not a place-and-route or generated-system
  Bluesim test; the hardware operator tests below are separate.
- `cargo test --release --locked --lib topk` in `hwsim`: parsing, packing,
  configuration, numerical masks, mock timing, stalls and a lowered graph.
- `python3 scripts/test_topk_hardware.py /tmp/topk-validation`: direct dense input,
  AccumRetile packing, real/mock timing, unary regressions and synthesis.
- `scripts/gen_topk_test_vectors.py`: 32 oracle rows from PyTorch BF16 stable
  descending argsort, covering 60/128/255/256 entries, k=0/k=width, ties, infinities,
  NaN padding and winners at index 255.
