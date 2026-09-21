# Origin of the frozen model's stage FIFOs

The internal-stage bypass implementation was introduced as a local experiment
by a prior Codex session using `gpt-6-astra`. It was not an upstream-main change.
The session ran in this user's local checkout; the log identifies the agent
and local session, not the physical person operating the computer.

Session log:
`/Users/konstantinhossfeld/.codex/sessions/2026/09/16/rollout-2026-09-16T17-20-34-01a0acbc-93f5-7473-9263-0f432e075d4c.jsonl`

- Line 7573, 2026-09-17 18:50:47.986 UTC (11:50 PDT): a Codex tool command
  copies `credit-yx-hardware` to `stage-bypass-hardware` and changes all
  `internal_fifos` constructors from `mkPipelineFIFOF` to
  `mkSizedBypassFIFOF(2)` in the IO, PMU, and compute group modules.
- Line 7678, 18:53:33.912 UTC: a follow-up command retains `mkPipelineFIFOF`
  at stage 0 as the reconfiguration boundary, with bypass FIFOs afterward.
- The experiment is described in
  `example/out/issue52-study/stage-bypass-experiment.json` and the
  "Pipeline experiment" section of `replay-once-and-scan-progress.md`.
  Those notes explicitly say production group FIFOs were not changed.
- The overlay was retained in subsequent frozen research source snapshots,
  including `main-ptfix-hardware`, used for the earlier buffer experiments.

The prior session's recorded goal was to find the performance limit and a fix,
first in elasticy/generated configurations and then in the compiler. This
establishes an agent-chosen experiment during that investigation, not an
explicit user instruction to select this particular FIFO implementation.

Current main chooses `mkPipelineFIFOF` directly in:

- `elasticy/src/SCU/Groups/Reconfigurable_COMPUTE_DIRECT.bsv:63`
- `elasticy/src/SCU/Groups/Reconfigurable_PMU_3META_COMPUTE.bsv:110`
- `elasticy/src/SCU/Groups/Reconfigurable_IO_3META.bsv:79`

These are hardware elaboration choices, not PackedConfigs or runtime settings.
The present investigation restores them only in isolated experimental snapshots.
