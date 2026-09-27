# Hardware compiler profiling

**Completed frozen measurement:** see [WHOLE-NODE-RESULTS.md](WHOLE-NODE-RESULTS.md). Complete representative-node cold build 4.20× faster; both variants pass all four gates with byte-identical runtime logs. Raw sandbox failures and their ABI-only recovery are documented.

Baseline source: fc2d79c6. Independent route candidate: 2845a99b.
Production integration is never modified by these experiments.

## Frozen end-to-end measurement

User requested a freeze after the completed bounded tests. Hardware is frozen at `c96c2d2f15358963bd470cedfdec11f982ccd1d6`: routing, shuffle bucket, metadata renderer, and scalar-width-1 packed addition. Baseline is `fc2d79c6`. No further candidate exploration. The old automatic full-core worker was stopped before it launched.

`whole_node.py prepare baseline` and `prepare combined` produced immutable source snapshots in `/tmp/pmu-whole-node-profile/{baseline,combined}/source`, with file hashes and the exact bsc-contrib revision. After explicit parent coordination (production builds and model simulations have priority), run `whole_node.py run baseline`, then `whole_node.py run combined`. Each starts with an absent build directory, uses the same existing build_node runner and diagnostic-only compiler wrapper, and includes dependencies, synthesized BSV, Bluesim C++, native compile/link, and ABI probe. Settings match production: monolithic-n4-4x4, class 9ea74373ac1d (six endpoints), scalar1, tile16, hybrid, C++ O0, ordinary link, two link jobs. No cache reuse. This measures a complete representative node class, not all six classes of the full system. Full-system claims require additional accounting.

Results: command.json, snapshot.json, build.log, result.json, memory-before.txt under each variant. Existing four functional fixtures and schedule comparison remain required before accepting the candidate. The completed results supersede this preparation status; see WHOLE-NODE-RESULTS.md.

## Previous diagnostic plan (superseded)

The experimental worktree contains independent routing (2845a99b), pure shuffle priority encoder (5b73c73d), and metadata renderer (abdd44f9) candidates. The deferred full-core comparison uses immutable combined-pure (routing, bucket, packed add), baseline, and routing-only snapshots; metaRender remains separate. Full-core benchmark is deferred until the production queue finishes and memory headroom permits. Micros do NOT establish whole-core or system speedups.

Measured candidates and rejected cases are in REPORT.md and BANK-CANDIDATES.md; raw timing JSONL files and equivalence logs are adjacent. Earlier exploratory scripts use `/tmp/pmu-build-profile` for fixtures and scratch output. The documented full-core snapshots use `/tmp/pmu-worktree-profile`; each variant has a source hash manifest, exact compiler command, and captured machine memory status. See fullcore-snapshot-location.json.

## Full-core experiment

`benchmark_core.py combined-pure`, then `benchmark_core.py baseline`, then `benchmark_core.py packed-noinline`, sequentially in an otherwise idle compiler window. All snapshots start with cold dependency caches; scalar bits=1, 16x16 tile, GRID_N=1, five-endpoint NODE_LAYOUT, hybrid fabric. No checks disabled. The worker waits for three safe memory samples and never signals production. `functional.py` uses the same flags/cache for existing MMU loan/return and 2304-tile local+neighbor+offchip fixtures, checking PASS markers, offchip counters, and synthesis boundaries. Runner compares complete runtime logs after normalizing only snapshot paths.

## Bank experiments

Run bank_split.py and bank_factor.py for compile measurements; then corresponding equivalence scripts. These are expected to FAIL timing equivalence, and their failure is a rejection gate. Never interpret Bluesim process status alone as test success. The retained proposed phase7 patch is not applied.

## Scope of equivalence

Routing comparison exhaustively tested all 4096 encoded coordinate tuples for each five/six endpoint layout. Other helper comparisons sampled 65536 or more inputs. None constitutes a proof of whole-PMU cycle equivalence; whole-PMU regression remains required before merge.
