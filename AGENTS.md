# Interconnect sizing

- The user has repeatedly specified **20 connections per physical link** for local connection tables. Preserve this local bound when enlarging the fabric.
- Do not size every local interconnect table from the total number of fabric source ports or DAM instances. A larger fabric does not imply more connections on each physical link.
- Distinguish connection bookkeeping from waiting setup requests. Queue bounds must follow local contention; preserve fallback/retry and cancellation behavior, and check overflow and hardware completion when changing capacity.

# GPT-OSS sweep interpretation

- The BS=1, ISL=131072 neighbor sweep measures one complete **full-attention** GPT-OSS layer (`layer_index=1`, zero-based), not an average layer or the whole model.
- GPT-OSS-120B alternates 128-token sliding-window and full attention (18 of each across 36 layers). Sliding-window layers have not been measured in this sweep.
- Preserve this scope in reported cycles/utilization and whole-model estimates. Do not multiply the full-attention layer timing by 36 and present it as measured whole-model latency; measure or separately model both layer types.

# Bluesim build performance memory

- Before changing or restarting a large Bluesim build, read [FAST_BUILD_NOTES.txt](investigations/hierarchical-interconnect/FAST_BUILD_NOTES.txt). It records the compact traces, tile boundaries, parallel BSV compilation, two BSC algorithm fixes, and targeted `-O0`/CSE workaround that produced the full model. Preserve completed artifacts and record per-source optimization overrides.
