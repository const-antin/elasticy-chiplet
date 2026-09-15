# Bounded validation complete

Shared-port End classification fixed on the first attempt. All 8 focused, 19 small-fabric and 17 full-fabric cases pass. Both 512-tile retile stress cases were excluded at the user's request and were never started. The completed small comparison has 34/34 identical phase windows versus the prior candidate.

The newer pinned naive scale-1 layer completes at 38,585 cycles with zero reported errors; previous matching-parameter run:38,577 (+8 cycles, +0.0207%). Archived same-program run:34,825, with a different hardware parameter configuration. Sub-34k performance is not achieved. This is dataflow completion validation, not an independent numerical neural-network oracle.

The candidate remains isolated in build/gh18-shared-input-fix; no commit or production-source promotion was performed. The original candidate10 source/evidence is preserved. No jobs remain running.

| Mode | N | Limit | Small store | Full store | Small read | Full read |
|---|---:|---:|---:|---:|---:|---:|
| accum_chunk | 128 | 2 | 0.969927 | 0.969927 | 0.007843 | 0.007843 |
| accum_group | 32 | 2 | 0.906195 | 0.906195 | 0.251473 | 0.251473 |
| accum_group | 128 | 2 | — | 0.974774 | — | 0.269332 |
| baseline | 2 | 2 | 0.410256 | 0.410256 | 0.426667 | 0.426667 |
| baseline | 8 | 2 | 0.853333 | 0.853333 | 0.895105 | 0.895105 |
| baseline | 128 | 2 | — | 0.988179 | — | 0.991288 |
| baseline | 2 | 20 | 0.453901 | 0.453901 | 0.477612 | 0.477612 |
| baseline | 128 | 20 | — | 0.988179 | — | 0.991288 |
| baseline_internal_shared | 1 | 2 | 0.288288 | 0.288288 | 0.258065 | 0.258065 |
| baseline_internal_shared | 2 | 2 | 0.520325 | 0.520325 | 0.503937 | 0.503937 |
| repeat | 1 | 2 | 0.174863 | 0.174863 | 0.576577 | 0.576577 |
| repeat | 128 | 2 | — | 0.289041 | — | 0.994235 |
| repeat | 128 | 20 | — | 0.289041 | — | 0.994235 |
| retile_b2l | 32 | 20 | 0.992248 | 0.992248 | 0.891986 | 0.891986 |
| retile_b2l | 128 | 20 | 0.836772 | 0.679270 | 0.242740 | 0.473964 |
| retile_l2b | 32 | 20 | 0.886580 | 0.886580 | 0.898246 | 0.898246 |
| retile_l2b | 128 | 20 | 0.547009 | 0.579349 | 0.297523 | 0.488841 |

Small entries come only from the same-source19-case validation. Missing entries were not rerun on that small fabric. Each full point passed the captured-input, mode-specific payload/count/order oracle.

The four-cycle ordinary chunk interval is not a fundamental repeat/retile requirement. The saved trace has the final read issue at661, next token arrival662, retirement/activation665, next issue666 and next output669. Existing issue-time chaining misses a token that arrives after the final read issues; no late-token continuation was added in this pass. Four-cycle output spacing means three idle cycles.

The 19-case full runner was interrupted cleanly after9passes to honor the reduced scope, then resumed on the identical binary with completed results preserved. The layer ran concurrently with independent runtime inputs. One full-fabric build took2461seconds.
