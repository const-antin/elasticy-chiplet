# Production changes for issue 64

The fix separates a DAM node's router origin from the physical chip's scheduler
corner. `set_topology(x, y, corner_x, corner_y)` propagates both through the system
and interconnect. Existing `set_location(x, y)` callers retain whole-chip
semantics. Non-chiplet DAM plans supply `(0,0)` as the chip origin; chiplet and
legacy uniform plans supply the corresponding chip origin. The BSV API also
supports slices of a chip whose origin is nonzero.

DAM protocol v4 carries all four coordinates in its one-time relocation frame.
The backend, native bridge and runtime reject stale protocol-v3 models. A
node class remains reusable across placements and design modes.

Directional router ingress now has `try_put_*` methods that return whether the
selected VC accepted the flit. Enqueue checks are explicit for that VC; guarded
first/dequeue semantics remain intact. Internal data and credit links, DAM
boundaries, and both BSV chiplet bridge variants acknowledge or spend bandwidth
only after acceptance. Rejected flits remain queued for retry. The old guarded
`put_*` methods remain available for compatibility, with conservative readiness;
production mesh links use the new acceptance interface.

The data egress FIFO is restored from 1,038 to 24 entries. This does not establish
a universal credit bound or prove all legal target-reset transitions safe.
There are no credit-reset changes in this patch.

The synthesized chiplet bandwidth wrapper now sizes its port vector for the
existing single physical lane per edge position. Its previous two-lane size
prevented the BSV chiplet system from type-checking.

## Regression coverage

- `VCAdmissionTest`: all four ingress directions; reject full VC0, deliver a
  response through VC1, then drain data without loss, duplication or reordering.
- `VCCornerTest`: global and offset chip slices obey the 14-credit window;
  legacy whole-chip scheduler injection retains its exemption.
- `VCBoundaryRetryTest`: explicit rejection retains the pending flit and both
  bandwidth grants until acceptance; subsequent cycles detect duplicate retry.
- Existing router routing, credit-return routing and chiplet bandwidth tests.
- Native transport and actual Bluesim BDPI checks, including separate node/corner
  coordinates and lanes above 64. The old BDPI test fixture's configuration
  envelope was updated to the production 8,192-bit width.
- DAM runtime completion/failure/backpressure tests, including both design modes.

Run the focused hardware suite with:

```sh
bash elasticy/test/Interconnect/issue64/run.sh \
  VCAdmissionTest VCCornerTest SwitchBoxFullTest VCCreditRoutingTest \
  ChipletDataLaneFinalTest VCBoundaryRetryTest
```

All six hardware tests passed. Software validation passed 66 Python tests,
12 Rust unit tests, eight DAM runtime tests, and four native/Bluesim transport
tests. The native tests include an AddressSanitizer regression for a one-word
configuration envelope: scheduler coordinates have dedicated storage rather
than borrowing the configuration buffer.

Flash decode C=1 placement could not complete because Symbolica reported an
existing unlicensed instance on the machine. C=1/C=2 completion therefore remains
unverified with this patch. The tiny workload checks use mock tensor memory and
four-bit scalars; they check transport and completion, not numerical accuracy.

## Real-workload validation

Both final production runs of `tiny_linear_two` completed with 24-entry egress
queues:

| Mode | Execution cycles | Quiet cycles after completion |
| --- | ---: | ---: |
| One chip, 9×10 cut into 4×4 nodes | 1,419 | 244 |
| Separate chiplets, 4×4 nodes | 2,067 | 108 |

The runtime reports are preserved in `results/production-onechip-report.json`
and `results/production-chiplet-report.json`. The baseline one-chip workload
stalled through cycle 5,000; the production patch completes the same placement.
The normal backend verified model/source identities and runtime artifact hashes.

Reproduce through the standard flow (omit `--separate-chiplets` for one chip):

```sh
DAM_BUILD_JOBS=2 DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1 \
python3.11 scripts/run_flow.py tiny_linear_two -c -p -x -e \
  --chiplets --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --separate-chiplets --elasticy-backend dam --dam-scalar-bits 4 \
  --dam-opt-level 0 --dam-max-cycles 5000 --out-dir /tmp/issue64-check
```

The measured runs reused their already compiled/placed graph with `-e`.
One-chip builds used `DAM_BUILD_JOBS=3`; chiplet builds used `2`.
