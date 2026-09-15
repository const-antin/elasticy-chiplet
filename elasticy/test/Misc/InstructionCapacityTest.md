# Instruction capacity regression

The decoder has 1024 entries: one count header and at most 1023 payloads.
`sim/dam/runtime/src/fabric.rs` tests 820 and 1023 valid payloads, overflow at
1024, malformed lengths, and agreement with the hardware capacity constant.
Changing the system limit from 512 to 1024 doubles the instruction `RegFile`
depth and widens its address from 9 to 10 bits. The first entry remains the
count header, so this storage change provides 1023 payload slots rather than
1024 payload instructions.

Run `cargo test --locked --manifest-path sim/dam/runtime/Cargo.toml`.

For the hardware boundary test, build:

```
make b_compile b_link TOPFILE=test/Misc/InstructionCapacityTest.bsv TOPMODULE=mkInstructionCapacityTest B_SIM_BUILD_DIR=build/instruction-capacity-test BIN_DIR=build/instruction-capacity-test/bin
```

Run the resulting binary from a directory containing `instructions.hex` with
header `000003ff`, followed by the numbers 1 through 1023 as eight-digit hex,
one per line. It must print `PASS: decoded all 1023 instructions without address wrap`.
The test checks every payload value, so addressing the header again or skipping
an entry fails. A file headed `00000400` with 1024 payloads must terminate during
decoder initialization without printing PASS. Bluesim may return exit status zero
for `$finish(1)`, so inspect its output as well as the process status.
