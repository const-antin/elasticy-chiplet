# Pull-request disposition for local consolidation

No PR has been published, commented on, closed, or transferred.

The user-selected source combination supersedes automatically merging every open feature. Historical reviews stay at their original GitHub URLs. The following are candidates for separate follow-up branches, not changes to add indiscriminately to the selected baseline.

| Source | Candidate target | Local disposition |
|---|---|---|
| elasticy #26 | integrated #12 | Existing DAM effort; check patch coverage against chosen DAM baseline before reopening work. |
| elasticy #28 | integrated #16 | Ragged metadata feature remains separate from baseline consolidation. |
| elasticy #29 | integrated #17 | Unary-sequence feature remains separate from baseline consolidation. |
| elasticy #30 | New follow-up if still needed | Throughput changes require comparison against verified PMU behavior. |
| elasticy #31 | None in this baseline | Virtual accumulator explicitly excluded by verified PMU source. |
| elasticy #34 | Remote-chain portion already in verified source | Do not bring its accumulator-residency policy into the selected baseline. |
| step_tl #26 | Draft follow-up | Preserve selected verified frontend e7ebd6aa; do not add unfinished Scan migration automatically. |

Target #8, #10, #11, #12, #16 and #17 already retain their native PR identity. Port their branches individually after the consolidated baseline is validated, preserving each original dependency/base. Do not repoint every PR to main.

GitHub inventory: 8 open RTL issues, 1 open compiler issue, 2 RTL discussions, and 3 frontend releases. The target already has 4 open issues and 1 discussion. Counts are a snapshot, not a backup. Wiki cloning returned repository-not-found for all three enabled private wikis; page availability/authentication needs verification before claiming a wiki migration.
