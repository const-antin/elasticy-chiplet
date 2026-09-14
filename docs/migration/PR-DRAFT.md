# Consolidate simulator, compiler and frontend with verified PMU behavior

Replace the three first-party submodules with ordinary directories while retaining their original Git histories and existing paths. The parent starts at `codex/dam-backend-integration`; general RTL comes from `codex/dam-bluesim-backend`, with verified PMU/memory behavior from `732ef6b3`. The compiler retains `wip/pnr-passes-and-diagnostics` features and incorporates verified changes through `4986d7d`; the frontend is pinned to `e7ebd6aa`.

The PMU implementation, types and memory wrapper are byte-identical to the verified source. Targeted compiler/IO adaptations preserve internal replay routing, indexed trigger boundaries, metadata stops and stream termination while retaining DAM relocation and unified IO. The new configuration encoding requires regenerating instructions. Virtual-accumulator and accumulator-residency changes beyond the verified source are excluded.

Build dependencies remain submodules, initialized by the revised bootstrap. Legacy branch-switching helpers cannot switch the monorepo accidentally. Parent decode ownership tests now match the selected frontend; numerical checks are unchanged.

Validation evidence is in [local-validation.md](local-validation.md), [compiler-validation.md](compiler-validation.md) and [rtl-validation.md](rtl-validation.md). It includes fresh-clone dependency setup, source equality/history checks, compiler/RTL generated-fixture execution, frontend decode numerics, DAM backend tests, and a frontend-to-compiler configuration/encoder smoke run.

GitHub conversations, historical PR reviews, releases and repository settings have not been migrated. Full-model cycle equivalence and full DAM hardware performance have not been established. Original repositories should remain available until remote migration and PR handoffs are separately completed.
