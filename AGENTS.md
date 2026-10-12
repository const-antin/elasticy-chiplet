# Interconnect sizing

- The user has repeatedly specified **20 connections per physical link** for local connection tables. Preserve this local bound when enlarging the fabric.
- Do not size every local interconnect table from the total number of fabric source ports or DAM instances. A larger fabric does not imply more connections on each physical link.
- Distinguish connection bookkeeping from waiting setup requests. Queue bounds must follow local contention; preserve fallback/retry and cancellation behavior, and check overflow and hardware completion when changing capacity.
