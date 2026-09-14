# Scheduler/Synth

## Purpose

This directory previously held synthesizable wrapper modules for individual scheduler types (IO, PMU, Matmul, Compute). These wrappers have been **deprecated** — `mkSchedulerCore` now accepts runtime FIFO arguments and is instantiated directly inside `mkModernHeteroSystem`. The remaining non-deprecated files are import-only stubs that exist to satisfy BSC's package dependency graph.

## Key Concepts

- **Deprecated synth boundaries**: The `SynthMatmulScheduler`, `SynthComputeDirectScheduler`, `SynthMetaScheduler`, `SynthPMUScheduler`, and `SynthIOScheduler` packages are empty stubs. Scheduler synthesis boundaries now live in `SchedulerImport.bsv` (one level up), which defines `mkIOScheduler`, `mkCUScheduler`, `mkMMUScheduler`, and `mkPMUScheduler`.
- **Import-only stubs**: `SynthSchedulerSubs_IO`, `SynthSchedulerSubs_PMU`, and `SynthSchedulerSubs_GRID` import shared types and parameters but define no modules. They exist so that the top-level system can import them without error if BSC resolves transitive package dependencies.

## File Inventory

| File | Description |
|------|-------------|
| `SynthMatmulScheduler.bsv` | Deprecated stub — matmul scheduler synth wrapper removed. |
| `SynthComputeDirectScheduler.bsv` | Deprecated stub — compute-direct scheduler synth wrapper removed. |
| `SynthMetaScheduler.bsv` | Deprecated stub — meta scheduler synth wrapper removed. |
| `SynthPMUScheduler.bsv` | Deprecated stub — PMU scheduler synth wrapper removed. |
| `SynthIOScheduler.bsv` | Deprecated stub — IO scheduler synth wrapper removed. |
| `SynthSchedulerSubs_IO.bsv` | Import-only stub; imports `Types`, `Parameters`, `ModernHeteroSystemImports`. |
| `SynthSchedulerSubs_PMU.bsv` | Import-only stub; imports `Types`, `Parameters`, `ModernHeteroSystemImports`. |
| `SynthSchedulerSubs_GRID.bsv` | Import-only stub; imports `Types`, `Parameters`, `ModernHeteroSystemImports`. |

## Key Interfaces

None — all modules have been removed or are import-only stubs.

## Dependencies

- `Types`, `Parameters`, `ModernHeteroSystemImports` (imported by the stub packages)

## Design Decisions

- **Consolidation into `SchedulerImport`**: The original design had separate synthesis boundaries per scheduler type in this directory. These were refactored so that `mkSchedulerCore` (a generic, parameterized module in `Scheduler.bsv`) is instantiated with concrete types in `SchedulerImport.bsv`. This eliminated redundant wrapper code and allowed schedulers to receive runtime FIFO arguments from the top-level system.
- **Stubs kept for compatibility**: The empty packages remain checked in so that existing `import SynthSchedulerSubs_*` statements in the system don't break compilation.
