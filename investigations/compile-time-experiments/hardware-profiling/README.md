# Hardware compiler profiling

Baseline source: fc2d79c6. Independent route candidate: 2845a99b.
Production integration is never modified by these experiments.

## Current status

The experimental worktree contains independent routing (2845a99b), pure shuffle priority encoder (5b73c73d), and metadata renderer (abdd44f9) candidates. The deferred full-core comparison uses immutable combined-pure (routing, bucket, packed add), baseline, and routing-only snapshots; metaRender remains separate. Full-core benchmark is deferred until the production queue finishes and memory headroom permits. Micros do NOT establish whole-core or system speedups.

Measured candidates and rejected cases are in REPORT.md and BANK-CANDIDATES.md; raw timing JSONL files and equivalence logs are adjacent. Earlier exploratory scripts use `/tmp/pmu-build-profile` for fixtures and scratch output. The documented full-core snapshots use `/tmp/pmu-worktree-profile`; each variant has a source hash manifest, exact compiler command, and captured machine memory status. See fullcore-snapshot-location.json.

## Full-core experiment

`benchmark_core.py combined-pure`, then `benchmark_core.py baseline`, then `benchmark_core.py packed-noinline`, sequentially in an otherwise idle compiler window. All snapshots start with cold dependency caches; scalar bits=1, 16x16 tile, GRID_N=1, five-endpoint NODE_LAYOUT, hybrid fabric. No checks disabled. The worker waits for three safe memory samples and never signals production. `functional.py` uses the same flags/cache for existing MMU loan/return and 2304-tile local+neighbor+offchip fixtures, checking PASS markers, offchip counters, and synthesis boundaries. Runner compares complete runtime logs after normalizing only snapshot paths.

## Bank experiments

Run bank_split.py and bank_factor.py for compile measurements; then corresponding equivalence scripts. These are expected to FAIL timing equivalence, and their failure is a rejection gate. Never interpret Bluesim process status alone as test success. The retained proposed phase7 patch is not applied.

## Scope of equivalence

Routing comparison exhaustively tested all 4096 encoded coordinate tuples for each five/six endpoint layout. Other helper comparisons sampled 65536 or more inputs. None constitutes a proof of whole-PMU cycle equivalence; whole-PMU regression remains required before merge.
