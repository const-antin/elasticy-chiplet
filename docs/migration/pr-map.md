# Pull-request migration

The selected consolidated implementation is published on main. Original PRs retain their native authorship, timestamps and historical conversations at their original URLs. The [portable archive](legacy-prs/README.md) contains all 52 source PR records, descriptions, comments, events, complete commit histories and patches, captured before migration closures. New draft PRs have new GitHub creation dates and are authored by the migrating account.

| Original PRs | Replacement | Base |
| --- | --- | --- |
| [const-antin/elasticy#30](https://github.com/const-antin/elasticy/pull/30) | [#41](https://github.com/const-antin/elasticy-integrated/pull/41) | `migration/pr-elasticy-30-base` |
| [const-antin/elasticy#31](https://github.com/const-antin/elasticy/pull/31) | [#42](https://github.com/const-antin/elasticy-integrated/pull/42) | `migration/pr-elasticy-31-base` |
| [const-antin/elasticy#34](https://github.com/const-antin/elasticy/pull/34) | [#43](https://github.com/const-antin/elasticy-integrated/pull/43) | `migration/pr-elasticy-34-base` |
| [stanford-ppl/step_tl#26](https://github.com/stanford-ppl/step_tl/pull/26) | [#44](https://github.com/const-antin/elasticy-integrated/pull/44) | `migration/pr-step_tl-26-base` |
| [const-antin/elasticy#28](https://github.com/const-antin/elasticy/pull/28), [const-antin/elasticy-compiler#10](https://github.com/const-antin/elasticy-compiler/pull/10), [prior integrated#16](https://github.com/const-antin/elasticy-integrated/pull/16) | [#45](https://github.com/const-antin/elasticy-integrated/pull/45) | `migration/pr-ragged-memory-base` |
| [const-antin/elasticy#29](https://github.com/const-antin/elasticy/pull/29), [const-antin/elasticy-compiler#11](https://github.com/const-antin/elasticy-compiler/pull/11), [prior integrated#17](https://github.com/const-antin/elasticy-integrated/pull/17) | [#46](https://github.com/const-antin/elasticy-integrated/pull/46) | `main` |

RTL#26 and compiler#5/#6 are already incorporated into the selected baseline. Target#10/#11/#12 heads are ancestors of consolidated main. Target#8 remains untouched.

Five drafts use historical review bases and must be reconciled onto main before merging. They preserve exact original proposed changes without replacing verified PMU behavior. Virtual accumulation and residency remain excluded from main. Unary #46 is based on main and passed 41 distinct Rust tests, two Python validators and compiler-to-BSV hardware checks; no fresh full production workload benchmark is claimed.

See [detailed reconciliation requirements](portable-pr-plan.md), [commit mappings](portable-branches.json), and [published PR identifiers](published-drafts.json).

All 11 previously open source PRs are now closed with migration links: eight are superseded by the six drafts and three were already incorporated. Existing target#16/#17 were superseded by #45/#46; target#10/#11/#12 were closed as incorporated. Target#8 remains open and unchanged. See [verified closure records](pr-dispositions.json). Closure timestamps reflect the migration date; pre-migration metadata remains in the historical archive.
