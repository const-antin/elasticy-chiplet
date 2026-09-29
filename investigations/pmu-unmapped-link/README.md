# PMU link update reaches an unmapped virtual page

The complete serial Llama3-8B layer replay aborted at cycle **1,143,996**:

```
PMU[0,1] apply_link_update: unmapped VP 39
Error: chiplet 0: ... after cycle Some(1143996) ... failed to fill whole buffer
```

The workload passed numerical STeP output/full-KV checks, strict lowered dataflow,
placement and instruction encoding. The hardware process failed; there is no
completed hardware latency or roofline result. The cause is under investigation.
`failure-tail.txt` preserves the observed error, and `manifest.json` records identity.

## Reproduce the observed hardware workload

Initialize `elasticy/bsc-contrib`; provide Bluespec (`BSC`), C++ (`CXX`), Python 3.10+
and Cargo, as described in `elasticy/sim/dam/README.md`. From the repository root:

```sh
git submodule update --init elasticy/bsc-contrib
python3 investigations/pmu-unmapped-link/reproduce.py --output /tmp/pmu-link-repro
```

The directory must not exist. `--prepare-only` validates and extracts the inputs
without building or simulating. Six hardware classes are built on first use;
full replay can take hours. `DAM_BUILD_JOBS=1` limits concurrent native builds.

The fixture contains the **exact 144 encoded instructions and 17 hex data files**
from the failing run, with per-file SHA-256 validation. No Python model packages,
external weights, absolute original paths, or instruction regeneration are needed.
`PackedConfigs.bsv` is included for inspection. Tensor payloads are mocked; metadata,
stream ordering, routes, memory allocation, spill and credit timing remain active.
This reproduces hardware control/memory behavior, not numerical arithmetic.

The observed run used `b78762fe`; all PMU/SCU BSV sources are unchanged at the
requested `integrate/main-new-models` base `6883a2cf`. The integration branch has
additional Scan lowering/schema differences, which do not rewrite this already
encoded fixture. Hybrid transport, one-bit scalars, host optimization 1, the
4x4-cut monolithic fabric, and read2/write1/period1 are explicit in the script.
The exact-cycle failure has been observed once; a second complete replay is not
claimed. The smaller-tile candidate running separately is not this reproduction.

Expected correct behavior: all 16 partitions complete and drain, with no PMU
mapping fatal. Do not suppress the fatal or count process exit zero alone as pass.
