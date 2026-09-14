# Repository publication and GitHub migration

Consolidated code was fast-forwarded onto `const-antin/elasticy-integrated:main` at `aa19e8f19d5e3dbaf84acf7ad0635c5f7caf35c1` on 2026-09-14. Source selection, implementation and validation remain documented in the other migration reports; their local-stage statements describe the earlier validation stage.

## Issues

All 21 source issues (9 open, 12 closed) were transferred natively. Verification checked original authors, creation and closure timestamps, open/closed state, labels, assignees, reaction counts, comment authors/timestamps and bodies. GitHub updates `updated_at`, assigns new issue numbers, and rewrites cross-references to their new destinations. Closed issues were transferred directly without reopening. See [verified mapping](issue-transfers.json).

## Discussions and wiki

Both source discussions were transferred natively: elasticy#32 to integrated#19 and elasticy#11 to integrated#20. Authors, creation timestamps, content, eight comments, two replies, open state, reactions and upvotes were verified; #20 retains the original pin. See [discussion evidence](discussion-transfers.json).

Authenticated checks confirmed that elasticy, elasticy-compiler and the target have no wiki pages. Compiler Discussions is disabled, and the frontend has neither feature enabled. There was no wiki content to migrate. The distinct const-antin/hwsim repository was not touched. See [wiki evidence](wiki-report.json).

## Pull requests

All 52 source PRs are represented in the [historical archive](legacy-prs/README.md). Six replacement drafts continue unfinished work; three already incorporated source PRs need no duplicate proposal. All 11 source PRs have been closed with migration links; five obsolete target PRs were also closed, with target#8 preserved. See [PR mapping](pr-map.md). Original native PR records remain in their source repositories; recreated drafts cannot retain native PR creation timestamps or review identity. Historical records in the archive retain that metadata.

Five drafts target dedicated historical bases and require engineering reconciliation before main integration. Excluded virtual PMU accumulation and accumulator residency remain outside main. Unary is main-based and has focused compiler/hardware validation. Source repositories and branches remain available; none was deleted or archived. Existing frontend releases remain at their original URLs.

The original github-inventory.json is a pre-migration snapshot. Current migration results are recorded in the linked mapping files.

Final checks re-read all 21 transferred issues and six draft heads/bases from GitHub, confirmed zero remaining source open issues/PRs, and preserved target#8. See [final verification](final-verification.json).
