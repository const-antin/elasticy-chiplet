# Restore step_tl as an upstream submodule

This reverses main's vendoring of `step_tl` without changing frontend behavior.
The restored gitlink points to `5df045dffc9dba8148ef16d04b80107352ee5eaa` in
`https://github.com/stanford-ppl/step_tl.git`, published on
`codex/restore-step-tl-main`.

Every frontend file and nested dependency pin matches integrated main
`5f29ef98119dd1955a5699427355dfb9ef8c1d36` byte-for-byte. The only added frontend file is `.gitmodules`,
which restores the two nested dependency URLs. The commit descends from the
original imported frontend `e7ebd6aa0383baa2658b979b77c17302ec0d1685` and retains main's later
stage annotations and phase-order changes.

Run `./scripts/bootstrap.sh` after checkout to initialize the recorded pins.
The bootstrap script, missing-checkout messages and repository documentation
now reflect the submodule layout. The compiler, hardware and simulator
implementations are unchanged.

Shuffle integration is a separate follow-up PR. This restoration does not
switch to the ISCA frontend or change the simulator/IR dependency pins.
