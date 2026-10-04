# CachePMU passthrough ring regression

A passthrough FIFO can process more than 32,768 tiles while retaining a much
smaller live window. Its logical cursors continue forward; physical tile
addresses wrap. A slot becomes reusable only when the returned payload has
been copied into `data_out_q`, not when its read request was issued.

The main patch adds a response-retired cursor and backpressures stores at a
full unread window. A two-port CReg orders response retirement before the
store guard in the same cycle. It adds no payload array and changes no address
width, cache geometry, ordinary chunk handling, or off-chip capacity.

## Reproduce the executed historical test

Requires Python 3, Bluespec BSC 2025.07, and a C++ compiler compatible with the
BSC installation. The accepted run used Ubuntu 22.04 and clang++. Put BSC and
clang++ on PATH, then run from the repository root:

```sh
python3 scripts/fixtures/cache_passthrough_ring/run_native.py --out /tmp/cache-ring-repro
```

The output directory must be new. The runner verifies and extracts the exact
330-file historical hardware dependency archive, compiles the real L1/L2/AXI
hierarchy in two families, and executes seven cases. Candidate hints-on and
hints-off share one compiled candidate binary; hints are a runtime input.
This is a substantial native compile. There is no wall-time kill or automatic
retry. Logs, actual wait returns, command/tool/source hashes and binary hashes
are retained before classification. On a shared machine, supply a compatible
runtime admission helper and its campaign registry root with
`--admission-helper` and `--campaign-root`. Compilation is serial in this
runner and must be coordinated separately with other builders; the runtime
helper does not reserve compiler slots. No host name or remote path is needed.

## Seven required native outcomes

| Case | Mode | Required result |
| --- | --- | --- |
| Original, hints on | 0 | Exact 32,768-tile overrun diagnostic |
| Fixed, hints on/off | 0 | 65,793 unique payloads per lease, two leases, End and 256 quiet cycles |
| Fixed, hints on/off | 1 | Full unread window held for 256 cycles, then all payloads and End drain |
| Fixed, hints on/off | 2 | Ordinary 32,768-tile overrun guard preserved |

The stimulus checks all 64 encoded payload bits and stop levels. Mode 0 keeps a
small live window; mode 1 withholds the consumer at a full window. Hints-on
mode 0 legitimately has zero backing requests: its ledger must prove 131,586
L1 hits, zero misses, dirty evictions entirely dropped as dead, and every
backing counter zero. Other payload modes require positive balanced backing
requests/responses. Ordinary negative controls exit through BSV `$finish`;
exit 0 alone does not imply success.

The one-endpoint test instantiates 1,024 L1 tiles (512 active), 512 L2 tiles,
scalar width 4, and a 32,768-tile backing address period. These are test arrays,
not a claim of production capacity or matched benchmark geometry. Exactly 48
known L2 tags/ranks RegFile warnings precede runtime initialization in this
small geometry; additional, changed, or later warnings are rejected. The
accepted seven native tests and their exit receipts are in `evidence/`.

## Source and validation scope

- Executed original CachePMU: `ee4c59d1b82834ec5541b23450450818026a23fe356b390a21258fb29e7b9acc`.
- Executed fixed CachePMU: `8b5c7cb4e4769b85db602c579e0612027776e37af609c9672a11525ade4d25b2`.
- Executed repaired harness: `cca93f35d93d284f5259057466233c6f72098477c775aa995c66c80053c0eec6`.
- The archive reproduces the executed instrumented source snapshot. It retains
  its ordinary-overrun diagnostic and existing statistics/protocol fixes.
- The main-based patch is a narrow semantic port. **Native validation of that
  main port is pending**, and its existing ordinary behavior is preserved.
  The archived historical tests are not relabeled as main tests.
- Full current-source cache/Qwen benchmark qualification remains pending.

Verify the published logs without native compilation:

```sh
python3 -m pytest -q tests/test_cache_passthrough_ring_repro.py
```

Historical native receipts preserve their original absolute paths solely as
provenance; the runner uses only repo-relative assets and your output path.
