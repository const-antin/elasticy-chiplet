# PMU pending-read and migration-link regressions

This package supports issues #108 and #109. It contains two stacked minimal patches, the unchanged native harnesses, exact historical source closure, and archived RED/GREEN evidence. The End retirement fix in PR #110 is separate and is not included in these patches.

## Validation scope

| Source | PMU SHA-256 prefix | Native result |
|---|---|---|
| Historical original | `c32a7dca7522cb3d` | Both targeted failures reproduced |
| Historical pending-reader fix | `3dda98ef3437fd52` | Same pending-reader harness GREEN |
| Historical combined fixes | `812ec72911e34545` | Same pending-reader, targeted migration and late control GREEN |
| Main `84b89479b7982d746c2b0bd30897e66721565eb3` | `6c61de37cd288981` | Fresh native qualification pending |
| Main + pending patch | `599d73be34e4e639` | Clean apply verified; native qualification pending |
| Main + both patches | `7df900c694cfb2da` | Clean stacked apply verified; native qualification pending |

The portable CLI below has passed ten semantic tests using the archived actual native logs. A fresh native run through this newly packaged CLI is pending. The full original 1152 hardware gate is also separate and pending; all six candidate models have built, but that does not imply a full-run PASS.

Historical tests used BSC 2025.07, Linux x86_64, clang 14, SIM_SCALAR_BITS=4, native optimization zero, one compile/link worker, no NODE_LAYOUT, and DAM_RUNTIME_KNOBS. The production knob BDPI helper is included with its original hash. DAM_* environment variables are cleared, so the full default 128-set pool initializes. The earlier BDPI=0/no-runtime-knob lease denial was a setup failure, not a behavioral RED.

## Patches

Apply from the integrated repository root:

```sh
git apply /path/to/pmu-review-package/patches/0001-pending-offchip-reader-main.patch
git apply /path/to/pmu-review-package/patches/0002-serialize-migration-link-main.patch
```

Patch 1 preserves an unresolved off-chip reader's cursor, request origin, remaining frame limit and discard flag; no payload is emitted or cursor advanced while its successor is pending. Retrying an already paid read requires fresh credit. A committed frontier indexed by off-chip sets prevents the bounded discard-successor exception from publishing uncommitted or recycled payloads; it is cleared on all allocation paths and copied for completed hosted payloads before migration releases SRAM. Physical responses are still consumed and counted while a logical reply is withheld. The bounded final-frame discard exception is preserved.

Patch 2 retains an update FIFO head only when its previous virtual page matches the page being evicted, including the mapping-flip cycle. The following cycle resolves the update through the visible off-chip mapping. Heads for unrelated pages remain eligible. Updates queued behind a matching head retain FIFO order.

Historical patches are kept separately under `patches/historical-*`. `patch-apply-proof.json` records complete source and patch hashes. The main-based patches have the same added/removed semantic lines as their historical counterparts; they do not bring over historical telemetry, DAM variants or End retirement changes.

## Reproduce the historical native cases

Prerequisites: Python 3.10+, a complete BSC installation (`bsc`, `bluetcl` and its libraries), clang++ and make on PATH; git is needed for fixed historical variants. Use package and output paths without whitespace. Builds may take substantial time. Each output directory must be new.

```sh
python3 run_native.py --historical original --expect red --output /tmp/pmu-original-red
python3 run_native.py --historical pending --tests pending --expect green --output /tmp/pmu-pending-green
python3 run_native.py --historical combined --expect green --output /tmp/pmu-combined-green
```

The runner extracts the compact historical archive into the output directory and verifies all 408 source hashes plus the Makefile before applying a fixed variant. It copies the unchanged harnesses, compiles the included BDPI helpers, invokes normal BSC through the repository Makefile, and verifies the source closure after building and running. It records tool versions, exact commands, source/test/helper hashes, binary/library hashes, raw logs and verdicts. No compiled object is shipped or reused.

The pending-reader fixture leases the public pool, stores two hosted pages, forces both pages off-chip with local writes, and reads an unresolved tail. It requires no reply for 512 cycles, then sends the actual Close and checks exactly one matching payload and stop-token response.

The migration fixture first calibrates an unpatched migration, measuring the actual physical NK BRAM commit and mapping flip. A late control measures the real public NEXT_SET message's pipeline latency. The runner derives the target stimulus cycle from those observed events, then requires `physical copy < on-chip patch <= map flip` for RED, or an actual queued patch held through that flip and applied via the visible off-chip mapping for GREEN. It does not assume a fixed cycle or infer migration from grant counts.

The observer wrapper adds generated-C++ printf/BRAM-peek instrumentation without changing BSV rules or scheduling. It fails explicitly if the compiler's generated names differ from the reviewed BSC 2025.07 form. Its only adaptations from the executed observer are portable compiler selection and a corrected diagnostic display of the v2p kind bit. Kind is bit 10; Maybe.Valid is bit 11.

For a fresh current-main qualification after applying the relevant patch:

```sh
python3 run_native.py --elasticy-root /path/to/repo/elasticy --tests pending --expect green --output /tmp/pmu-main-pending
python3 run_native.py --elasticy-root /path/to/repo/elasticy --expect green --output /tmp/pmu-main-combined
```

These main-source runs are pending. A missing source dependency, runtime helper, observer symbol, simulator/library, expected marker or required physical traffic row is a setup/regression failure. The runner cannot turn missing instrumentation into GREEN.

## Evidence and verdicts

Bluesim returned zero after the historical `$fatal`. Behavioral verdicts therefore require the specific failure or success marker plus its witness, rather than exit status alone. Lease denial and other failures are rejected.

Pending RED has an actual physical read and 16 eviction writes. Pending GREEN reports 73 reads while Close is withheld, 74 after resolution, and 16 eviction writes. The migration target RED fatals before its final `print_stats`, so its final physical read count is unavailable and is not inferred from grants. Its actual physical NK commit and map-flip events prove the race. The same-binary calibration reports zero reads and 16 eviction writes; the matched late control separately reports one read and 16 eviction writes. Combined migration GREEN reports one physical read, 16 eviction writes, and two exact remote payloads.

`evidence/log-excerpts.md` contains short original log excerpts. Full small native logs and original result JSONs are in `evidence/`; root's independent combined import verification is included. `historical-source-closure-manifest.json` validates every archive member, and `package-manifest.json` hashes package files and preserves executable modes.

Run the local semantic suite without building hardware:

```sh
python3 -m unittest discover -s . -p test_runner.py
```
