# Bounded validation completed

See FINAL_STATUS.md for all17full-fabric measurements and the completed layer run.

- Shared-input End fix passed on its first attempt:8focused,19small-fabric,
  17full-fabric cases. All34matched small-fabric phase windows are unchanged.
- Both512-tile retile stress cases were skipped at the user's request; neither started.
- Newer naive scale1 layer:38,585cycles, zero reported errors, +8cycles versus the
  previous matching-parameter run. Dataflow/completion oracle; placeholder arithmetic.
- Source remains isolated in build/gh18-shared-input-fix. No production promotion
  or commit. Original candidate10 sources and evidence are preserved separately.
- No validation processes remain running.

full-validation.csv and summary.json contain the measurements. validated-sources.tar.gz,
source-provenance.json, full-provenance.json, build logs, per-point program/input/log
artifacts, and manifest.json retain the evidence. The script copies here record the
commands; execute the originals from build/gh18-shared-input-fix. Source and binary
hashes were rechecked after the runs.

chunk-gap-evidence.json records the separate, unmodified late-token issue:
lookahead arrives after the last-read issue check, so retirement activates it later.
No short-chunk performance optimization was attempted in this validation pass.
