# Spatial Llama reductions and RoPE

`scripts/llama_spatial` transforms the exported Llama graph before either physical
packing or out-of-context operator lowering. Both backends must use the same
resulting `llama_parallel.pb` SHA256 for a size. Do not apply this pass to a
running experiment or replace its artifacts.

The pass reuses the existing Add operators for Q/K/V, output projection, Gate/Up,
Down, and residual normalization. Rectangular source regions reduce along both
arms of each row in parallel, then along both arms of the center column. Two
independent output lanes alternate between the two middle coordinates. Every
edge into these Adds is local or one mesh hop. Local partials combine first.
SwiGLU consumers stay beside the corresponding Gate/Up results.

Head-private RoPE chains stay in the chiplets consuming that KV head. A logical
XY-demand guard retains an already feasible input mapping when balancing would
exceed 20 connections on a directed link. This is a conservative graph guard;
physical packing and routing must still pass their own capacity checks. K/V writers
remain colocated. Readers, Scan operators, stream shapes, phase IDs and total
operator counts are preserved. Compiler-inserted terminal consumers are pinned.
No additional off-chip reads or prefetch data storage are introduced.

The stable softmax attention merge is a separate compound Max/Exp/Mul/Add tree;
this pass does not rewrite it and does not claim all its logical edges are one
hop. The depth report includes it separately. Add depths are operator stages,
not measured clock cycles. Reassociation preserves partial-product membership,
but floating-point bit equivalence is not claimed.

## Reproduce

Use a Python environment with protobuf and the generated schema belonging to
the input graph. Set `LLAMA_SCHEMA_ROOT` to its `src` directory:

```sh
export PYTHONPATH="$PWD/scripts"
export LLAMA_SCHEMA_ROOT="$PWD/step_tl/src"
python -m llama_spatial path/to/input-step path/to/new-step
python -m llama_spatial.regression path/to/input-step path/to/new-step
```

The exact six input snapshots are committed, including metadata and reader
plans. To reproduce the recorded six output hashes in a fresh directory:

```sh
python scripts/reproduce_llama_spatial_graphs.py /tmp/llama-spatial-reproduction \
  --schema path/to/generated-schema/src
```

The destination must not exist. Inputs include `llama_parallel.pb`, `manifest.json`,
`parallel-kernel-contract.json`, reader plans and metadata files. All are copied;
the two manifests receive the new graph hash. `neighbor-reductions.json`,
`head-rope-placement.json` and `spatial-audit.json` record placement, exact
membership, hash and reduction depths. Regression deliberately duplicates a
partial, moves an Add far away and changes a reader; each must be rejected.

The six-size campaign uses 16/32/64/128/256/512 chiplets, BS1, context8192,
one shared off-chip read credit per chiplet cycle and original phase priority.
Placed runs use grid_n5, the R7 Scan-PMU, 10-cycle package hops and one-cycle
internal hops; OOC retains its operator-context semantics. MBU is measured from
start after programming through final output End, with setup and worker wall
time reported separately. A static graph audit is not a placement-fit or
simulation-completion result.
