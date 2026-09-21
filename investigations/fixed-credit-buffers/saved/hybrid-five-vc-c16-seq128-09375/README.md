# Saved hybrid flashdecode: five VCs, C16, sequence length 128

The measured busy-window mean is **0.9375 tiles/cycle**, versus 0.8587 with four VCs: **+9.18%**. Reader104 produces 4689 tiles and reader120 produces 4686 tiles in cycles 10000–15000 (0.9378 and 0.9372).

The program, all input files, runtime binary, placement, 16 contexts, and sequence lengths are identical to the saved .859 experiment. Ordered reader-request prefixes match for 10885 and 10397 requests. The critical g129→g123 flow uses a private path for all 2340 measured data injections, versus none with four VCs.

## Exact hardware change

Source commit: `3533ff1a1eab2b21e49180925a01f0fee3626f99`, plus `hybrid-five-vc.patch` and the passive reader trace patch. Five total VCs comprise four private VCs and one fallback VC. Directional capacity grows from 8 to 10 slots, retaining depth 2 per VC. Boundary skid capacity automatically grows from 4 to 5 slots. Data/control widths grow from 1364/472 to 1365/473 bits. Fallback credits stay 14; destination capacity stays 24. Internal group PipelineFIFOFs are unchanged.

This is a saved experimental configuration; the repository's default hardware configuration remains unchanged.

## Reproduce

With retained local binaries, run from repository root:

```sh
python3 investigations/fixed-credit-buffers/saved/hybrid-five-vc-c16-seq128-09375/reproduce.py --out /tmp/five-vc-reproduction
```

The script checks the complete saved-file SHA inventory and recorded binary hashes, then requires the exact measured window counts. Local Unix sockets are required. `--model` and `--runtime` allow relocated binaries. `--allow-rebuilt-model` permits documented rebuilt binaries but still checks measured counts.

To rebuild, archive the source commit into a separate directory, provide `elasticy/bsc-contrib`, and apply both saved patches from that archive's `elasticy` directory. Run its `sim/dam/build/build_node.py` with `--grid-n 2 --grid-x 2 --grid-y 2 --scalar-bits 4 --opt-level 0 --jobs 4 --transport-mode hybrid --build-dir <fresh-directory>`, with BSC and CXX set. The ordinary model requires only the passive reader patch to reproduce throughput; endpoint/link profiling is optional. `plain-model.json` records the ordinary build. Large binaries and raw logs remain locally under `example/out/issue52-study` and are not committed.

## Scope

All runs deliberately stop at 18000 cycles; the incomplete-job exit is expected. Tensors are mocked. This establishes a busy-window performance result, not full-job completion or numerical attention correctness. The .9375 figure applies to length128 sequences, not the original short mix.

See `BOTTLENECK.md` for the remaining physical-link limits and `JOURNEY.md` for the overall investigation summary.

The uninstrumented model reproduces the exact busy-window counts and all 69659 recorded reader events, including their cycle timestamps. See `trace-verification.json`.

See [COMPILE_FLOW.md](COMPILE_FLOW.md) for the exact two FIFO-PMU insertions, omitted experiments, placement/packing/context changes, and clean-source rebuild commands. `rebuild_program.py` reconstructs the saved BSV from the preserved compiler output and ordered patches.
