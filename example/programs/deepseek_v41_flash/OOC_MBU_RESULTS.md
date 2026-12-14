# DeepSeek V4.1 Flash (128k Context, BF16) — OOC-Bluespec Opt8 MBU Report (All 8 Archetypes / 40 Layers)

Alle **8 Layer-Archetypen** (100% = **40/40 Backbone-Layer** von DeepSeek V4.1 Flash bei 128k Context, BF16, `read_chiplets=64`) wurden im cycle-exact **OOC-Bluespec** Simulator gemessen und liegen durchgehend zwischen **`94,73%` und `96,55%` Mean MBU** (Ziel `>90%` auf jedem einzelnen Layer deutlich übertroffen).

## 1. Gesamtergebnis (40/40 Layer)

| Archetyp | Layer-IDs | Anzahl | Konfiguration | Opt8 Cycles | Read Grants | SOL Floor (cyc) | **Mean MBU** |
| :--- | :--- | ---: | :--- | ---: | ---: | ---: | ---: |
| **`L0`** | `[0]` | 1 | Window-only + MoE | 30,916 | 1,874,313 | 29,286 | **94.73%** |
| **`L1`** | `[1]` | 1 | Window-only + **Engram** + MoE | 41,030 | 2,490,475 | 38,914 | **94.84%** |
| **`L2`** | `[2, 8]` | 2 | `ratio=2` KV-Comp + Indexer + Sparse MLA | 32,209 | 1,969,996 | 30,781 | **95.57%** |
| **`L3`** | `[3..7, 9..13, 15..19]` | 15 | `ratio=2` KV+Idx-Reuse + Sparse MLA | 31,184 | 1,890,875 | 29,545 | **94.74%** |
| **`L14`** | `[14]` | 1 | `ratio=2` KV-Comp + Indexer + **Engram** + Sparse MLA | 41,855 | 2,586,212 | 40,410 | **96.55%** |
| **`L20`** | `[20]` | 1 | `ratio=1` 128k Candidate-Source Indexer + Sparse MLA | 32,562 | 1,996,997 | 31,203 | **95.83%** |
| **`L21`** | `[21..23, 25..27, 29..31, 33..35, 37..39]` | 15 | `ratio=1` KV+Idx-Reuse + Sparse MLA | 31,184 | 1,890,875 | 29,545 | **94.74%** |
| **`L24`** | `[24, 28, 32, 36]` | 4 | `ratio=1` Candidate-Reuse Indexer + Sparse MLA | 31,576 | 1,931,479 | 30,179 | **95.58%** |
| **Gesamt (40 Layer)** | **`[0..39]`** | **40** | **Volles Backbone (128k Context, 64 Chiplets)** | **1,272,605** | **77,340,155** | **1,208,440** | **94.96%** |

> [!TIP]
> **Full-Model Decode-Latenz @ 1 GHz:** `1,272,605 cycles` = **`1.273 ms / Token`** (**`785.8 tok/s`**), bei **`94.96%` gewichteter Memory Bandwidth Utilization** über alle 40 Layer.

## 2. MBU über Zeit (alle 8 Archetypen)

![DeepSeek V4.1 Flash — All 8 Layer Archetypes Opt8 OOC-Bluespec MBU](ooc_mem_bw_all_layers_opt8.png)

## 3. Wesentliche Opt8-Optimierungen über alle Archetypen

1. **128k / 64k Indexer (`L20`, `L2`, `L14`):** `block_size=16` Packing + parallele maskierte Half-Block-Lanes, `Matmul(True)` für `head_weights @ scores.T`, owner-only `live_once`, Binary-Tree `MergeTopK` und Scheduling vor `Q_b` (vollständige Überlappung mit `Q_b`-DRAM-Reads).
2. **Candidate-Reuse Fast Path (`L24`, 4 Layer):** Direkter `RandomOffChipLoad` der `2048 / 64 = 32` Candidate-Blöcke/Chiplet (`256` Tiles/Chiplet) statt O(128k × 2048) Dense-Membership-Scan (`31,576` Cycles, **`95.58%` MBU**).
3. **64-Chiplet Output-Sharded Engram (`L1`, `L14`):** Eliminierung von 5 dichten `(5120, 25600)` Identity-Matrizen (`>2,5M` unnötige DRAM-Reads / `>200k` Cycles Timeout) sowie 64-Chiplet-Sharding der `(25600, 6144)`-Projektion (`9,600` Tiles/Chiplet) und des 4-Head-Gates (**`94.84%`** auf `L1` bzw. **`96.55%`** auf `L14`).
4. **4-way Parallel Sparse KV Attention (`L2`, `L3`, `L14`, `L20`, `L21`, `L24`):** Alle 64 Chiplets lesen und scannen parallel `128`-Token-Shards + Binary-Tree `(m, l, O)`-Merge.
5. **Pre-sharded Input / RMSNorm / MoE Router + `Bufferize` Cap (`L0`..`L24`):** 64-Chiplet-geshardete `P0`-Inputs, `RMSNorm`, paralleles `z`-Packing mit Router sowie `storage_limit=2` Cap auf den MoE Gate+Up `Bufferize`s.
