# Correctness and throughput changes

| Problem | Accepted change |
|---|---|
| Output acknowledgement serialized local reads | Separate retirement queue and pipelined local read issuance |
| Gaps while waiting for the next chunk reference | Reference lookahead and issue-time chunk chaining |
| External or internal references could be accepted without retiring their source | Couple token acceptance to its own dequeue/retirement path |
| Shared data/token input misclassified the trailing End | Classify End according to whether the reference stream closes internally |
| Storage-credit updates could race between wrapper rules | Canonicalize accounting and refund retile credits in row units |
| Allocation could starve reclamation | Require allocation to be able to make progress |
| Accumulation positions/set bookkeeping were too small | Size tracking to supported local capacity |
| Accumulation partials could spill into unsupported storage | Keep read-modify-write partials local and wait for reclamation |
| Accumulator drain inserted a redundant cooldown | Skip it only when no link metadata update is pending |
| Ordinary first tile waited for previous chunk metadata cleanup | Separate local nonterminal first-tile store rule using the independent data port |
| Retile neighbor reads crossed requested segments | Bound returned frame count and preserve physical continuation links |
| Retile continuation could be issued twice at retirement | Bind next-issued state to each response and respect it on acknowledgement |
| Off-chip retile traversal lacked parallel context | Carry and advance parallel-read context on that path |
| Metadata stream termination assumed64entries; stop levels disagreed with shape traversal | Close at configured length and emit the scalar metadata stop levels matching the reference model |
| Benchmark could accept runtime errors or incomplete/misordered data | Reject runtime diagnostics and validate mode-specific payloads, ordering and counts |

Some defects were exposed during development; this list does not claim they all existed in the issue-opening version. The issue remains a performance discussion: short streams, remote storage and retile fill/read gaps can remain below the original threshold.
