# Pinned naive scale-1 layer — completed

The metadata-level candidate completes at38,577cycles with no recognized runtime
errors. The archived same-program run completes at34,825: this candidate is3752
cycles (10.77%) slower. It does not meet the sub34k aspiration.

This validates dataflow completion only. There is no independent arithmetic
oracle for this layer run. Exact payload/count evidence for memory operations is
retained in the separate small/full benchmark artifacts.

Program and71input hashes are recorded in run-provenance.json. Inputs remain in
the pinned build/gh18-naive-scale1/encoder workspace; runtime generated output
files are not assumed to be inputs. The candidate patch and base commit are in
../candidate-metadata-level/. The full trace is gzip-compressed and verified by
roundtrip hash. Root production source has not yet received the private fixes.

Comparison qualification: archived trace tiles are256bits; current tiles are1024bits. Base commit623dde1d changed TILE_SIZE_C4->16 and SCALAR_C16->4. The cycle increase cannot be isolated to the PMU edits. See comparison-limits.json and base-parameter-change.patch.

Arithmetic scope clarified from the exact full-build source hashes:
`arithmetic-model-scope.json` confirms that MMU BinaryMap returns unspecified
values and scalar binary operations ignore opcode. This is a timing/dataflow
model, so numerical linear-layer correctness is not a meaningful additional gate
for this PMU task. PMU payload/order/count/End checks remain required and covered
by their dedicated benchmarks. This finding does not explain the cycle gap.
