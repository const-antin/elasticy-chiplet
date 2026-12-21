# Modular 9-`(* synthesize *)`-Module PMU Architecture

## 1. Overview & Motivation

The Elasticy Patterned Memory Unit (PMU) evolved rapidly in `BSV_PMU.bsv` and `SynthBSV_PMU.bsv` as a feature-rich single-module hardware prototype that successfully validated linked-list `Bufferize`, neighbor memory lending, `SmallPool` folding, resident and distributed atomic RMW accumulation (`BF16`/`FP32`/`INT32`), `256`-head `Parallel` L2B/B2L strided drain, `128`-bucket `Shuffle`, PR #2 `16`-context Out-of-Order (OoO) IO prefetching with `order_idx` reserves and tail-drop, PR #3 `32`-slot diagonal `RetileTranspose`, and PR #12 multi-neighbor read reordering.

As those capabilities converged inside a single Bluespec SystemVerilog (`(* synthesize *)`) compilation scope (`13,987` total lines / `10,522` active code LOC, `291` elaborated rules, $R^2 = 84,681$), cross-feature state and schedule interactions naturally accumulated:
- Elaborating `mkSynthBSV_PMU` at `SIM_SCALAR_BITS=16` (`4,096b` BF16 tile) required **`447.97 s`** (`3.10 GB` RSS) and emitted a **`211.42 MB` `.cxx`** translation unit requiring **`300–391 s`** to compile at `-O2`.
- Cross-page neighbor reads and mode neighbor writes operated in stop-and-wait bursts (`0.13–0.50 tiles/cc` read, `0.33–0.69 tiles/cc` write), and multi-hop neighbor pooling was bounded to `BFS_DEPTH <= 2` and `1,121` virtual pages (`8,968` tiles = `4.38 MiB`).
- Subtle cross-rule port interactions surfaced in post-merge integration (`mkIOPrefetchTwoNeighborsTest` `portA` response-FIFO overrun at `cc=30002`, `mkIOPrefetchGrid2CapacityTest` release stall at `cc=21025`, and `mkPMUPassthroughSingleStallTest` non-rearming post-stall bypass at `0.446 tiles/cc`).

This architecture decomposes the PMU into **9 monomorphic `(* synthesize *)` modules** connected via `PMUModularIfcs.bsv` while preserving `SynthBSV_PMU_IFC`, `MemoryBackendIfc`, `BSV_PMU_IFC`, and all `6 x 4` directional neighbor mesh ports **100% unchanged** (zero testbench interface edits).

![PMU Architecture Evolution: Single-Module Prototype vs. 9-Module (* synthesize *) Architecture](figures/pmu_modular/fig1_architecture_9synth.png)

---

## 2. Seven Structural Couplings in the Single-Module Prototype & Modular Design-Pattern Resolutions

### 1. Single Compilation Scope $\rightarrow$ Parnas Information Hiding & Ousterhout Deep Modules
- **Baseline Coupling**: Combining ingest pattern algebra, egress lookahead/repeat/parallel/shuffle iteration, virtual-to-physical page translation, off-chip lazy eviction, OoO IO prefetching, diagonal tile transposition, and 4-direction mesh routing in one flat rule graph produced `291` rules ($R^2 = 84,681$), `CAN_FIRE` predicates up to `16,279` AST literals, `203` manual urgency pragmas (`194` `preempts` + `9` `descending_urgency`), and `15` compiler-split rules (`12`-way `phase7_store`).
- **Modular Resolution**: Partition into **9 monomorphic `(* synthesize *)` modules** where each module hides one orthogonal design secret behind a narrow `Bits`-only boundary (`39` total rules across the 8 core submodules, $\sum_{\text{core 8}} R_i^2 = 283$, **`0` `preempts` anywhere**, **`0` compiler-split rules**, max `CAN_FIRE` reduced **`122.4x`** to `133` AST literals at top / `3–43` in core submodules).

### 2. Pass-Through Wrapper Shell $\rightarrow$ Co-Located GoF Mediator / Facade (`mkSynthBSV_PMU`)
- **Baseline Coupling**: `SynthBSV_PMU.bsv` acted primarily as a wire-forwarding wrapper (`64 / 78 = 82.1%` shallow wire pass-throughs, Ousterhout depth `0.66`, `138` explicit wires across `BSV_PMU` + `SynthBSV_PMU`), exporting rule-driven combinational wires (`capacity_final_read`) across module boundaries.
- **Modular Resolution**: `mkSynthBSV_PMU` co-locates unbuffered `CommitIfc` handshake timing, GH #75 same-cycle `canon_rank_count` chunk/tile capacity refunds (with non-collapsing `drain_retire_q` `SmallPool` refunds, non-SRAM chunk-tail un-gating, and `rg_rob_cnt < 8` local-SRAM final-chunk retirement gating), an **8-walker parallel chained Link-TLB footer prefetcher (`canon_footer_walkers`)**, and a collision-free **`8,192`-page sequential ordinal page-link LUTRAM (`accum_seq_pg_rf`)** for multi-donor grouped accumulation directly with passive `[0] value < [1] Action` synthesized child servers (`99.85%` method `CF-Ratio`, `0` cross-boundary rule-driven wires).

### 3. Replicated Mapping State & Shared BRAM Ports $\rightarrow$ Single Source of Truth & Symmetric Server (`mkPhysicalTileBankServer`)
- **Baseline Coupling**: Six overlapping page tables (`v2p_A`, `v2p_B`, `v2p_C`, `shared_pages`, `shared_remote_pages`, `rt_pg_table`) and up to `35` writer rules per state element (`16` rules on `freelist`, `11` on `mem_bram.portA`/`portB` behind `3`-deep `mkBRAM2Server` adapters) caused `portA` read/write contention (`0.50 tile/cc` `fifo_replay` and the `cc=30002` `mkIOPrefetchTwoNeighborsTest` adapter overrun).
- **Modular Resolution**: `mkPhysicalTileBankServer` is the sole owner of `BRAM_DUAL_PORT` `mem_bram` (**`portA` = 100% writes, `portB` = 100% 1-cycle tagged reads + 1-cycle write-first collision bypass**, `0` adapter overrun risk), `oc_bram`, a single `1,152`-entry `bank_map`, a unified **`II = 1.00` pipelined 6-op `AtomicRMWUnit`**, and a 1-cycle 8-rank bitmap eviction directory, serving local `portL` and remote neighbor donor `portN` symmetrically (`98.89%` method `CF`, max write fan-in `2`).

### 4. Coordinate Visibility & Remote Link Chasing $\rightarrow$ GoF Virtual Proxy + Link-TLB & Donor `BankPageFooter`
- **Baseline Coupling**: `NEXT_SET` page links resided in remote donor `mem_np` tables updated over an out-of-band `out_upd` control channel (plus `2` dedicated off-chip link BRAMs `oc_nk_bram` and `oc_np_bram`), serializing cross-page neighbor reads (`RTT + 6 cc` per 8-tile page = `0.13–0.50 tiles/cc`) and cross-page mode neighbor writes (`0.33–0.69 tiles/cc`).
- **Modular Resolution**: `mkWriteAG` and `mkReadAG` operate purely over `PageSlotId` (`100%` method `CF`, write fan-in `1.00`). `mkPhysicalTileBankServer` stores an in-band **`BankPageFooter`** per physical page (`1,152` entries, eliminating both off-chip link BRAMs and cross-VC link races), cached client-side in an `O(1)` **`2,048`-entry (`4 x 512`) Link-TLB** in `mkVPDescriptorCore` (with 0-write-port `rg_way_valid[4]` retirement bitvectors and 0-extra-port `lookup_cached_link` chaining) and a **`512`-entry Link-TLB** in `mkOoOPrefetchAG`, paired with `mkVirtualSpillClient`'s **`16`-page (`128`-tile) `mode_ready_q` lease cushion** (with multi-reply `RspSpace(Yes)` harvesting and `II = 1` local-lease pipelining), `bank_ready`-gated 1-cycle-adjusted local allocation headroom snapshots (preventing false neighbor spills at startup or across synthesized boundaries), `hasRemoteAccumHazard` remote RMW read-after-write ordering, same-cycle link+write dual-pop rings, footer-first `mesh_req_data_q` arbitration, and a **`48`-slot (`32` `CH_MODE` + `16` `CH_IO`) O(1) `RobTag` Reorder Buffer** (`1.00 tile/cc` across `1..4` mesh hops, `RTT <= 32 cc`, in the same single `RAM64` 6-LUT FPGA depth).

### 5. Shared Reset & Single-Channel ROB Lifetimes $\rightarrow$ 3 Disjoint Reset Domains & `CH_MODE` / `CH_IO` Split
- **Baseline Coupling**: Mode reconfiguration, persistent 16-context OoO IO prefetching, and neighbor donor hosting lived in one module scope, and sharing one ROB channel between `fifo_replay` (producer) and Mode Read (consumer) risked HoL deadlock at `storage_limit = 2`.
- **Modular Resolution**: Separate **Reset Domain A** (reconfigurable Mode Frontend & Retile stage), **Reset Domain B** (persistent `mkOoOPrefetchAG` owning all 16 OoO contexts, `Total` `K=0` and `Total - K` quotas, `25%` Order-0 reserve, and `128`-entry `ooo_prev_sram` dynamic OoO tail-drop/rewind), and **Reset Domain C** (persistent `mkVirtualSpillClient`, `mkPhysicalTileBankServer`, `mkPMUSpillMeshRouter`), with ROB slots partitioned into **`CH_MODE[0..31]`** (`32` slots covering `1..4`-hop mesh RTT) and **`CH_IO[32..47]`** (`calcModeVtmInflightZero` strictly isolated to `CH_MODE`).

### 6. Storage-Coupled Transpose Rules $\rightarrow$ Composable GoF Pipe-and-Filter (`mkDiagonalTranspose32Stage`)
- **Baseline Coupling**: Wiring 32-slot diagonal transpose directly into `mem_bram` rules required a separate `rt_pg_table`, collided with `store_fifo_data` on `portB`, and bypassed 3-tier neighbor spill.
- **Modular Resolution**: `mkDiagonalTranspose32Stage` is a pure streaming egress filter (`16 x 32` diagonal skew LUTRAM banks + barrel rotators, `{can_accept_beat, put_beat} CF {has_output, peek_output, ack_output}`, `100%` method `CF`, `167` discrete register bits), unlocking 3-tier neighbor spill for 1D and non-RMW 2D retiling while preserving `II = 1.00` (`gaps_gt1 = 0`) across all 16 CI phases.

### 7. Fixed-Radius `remote_vpt` & Non-Tree Broadcast $\rightarrow$ Self-Describing `PageHandle` & Canonical XY Spanning-Tree
- **Baseline Coupling**: Representing remote leases via a local `1,152`-VP translation table capped total borrowed neighbor capacity at `1,121` pages (`8,968` tiles = `4.38 MiB`, stranding `4,344` tiles even at `BFS_DEPTH = 2`), while non-tree multi-hop `ReqSpace` forwarding scaled as $O(3^D)$.
- **Modular Resolution**: Every page is named directly by a self-describing **`PageHandle = VPReference { PMUCoord x, PMUCoord y, VirtualPointer vp }`** (`0` translation-table growth for any radius), and `mkPMUSpillMeshRouter` broadcasts `ReqSpace` along a **Canonical XY Spanning-Tree** (`Origin -> {E,W,N,S}`; `E/W transit -> {same X, N, S}`; `N/S transit -> {same Y only}` while `depth < PMU_BFS_DEPTH`, defaulted to **`PMU_BFS_DEPTH = 6`** in `Parameters.bsv` to pool `30` on-chip PMUs = `30,720` tiles from `(2,1)` on `monolithic-n4-4x4` with zero mock-HBM spill cliff), visiting every donor in Manhattan diamond $|dx| + |dy| \le D$ **at most once** with **$O(1)$ memory per PMU** (`41,984` tiles = `20.50 MiB` verified at `D=4` on `9x9`; `26,624` tiles = `13.00 MiB` verified at `D=8` on `28`-PMU `GRID_N=2`).

---

## 3. Architectural Diagrams

### 3.1 Nine-Module `(* synthesize *)` Hierarchy & Three Reset Domains

```mermaid
flowchart TD
    subgraph DOM_A["Reset Domain A — Mode Reconfigurable Frontend & Streaming Retile Plane"]
        TOP["1. mkSynthBSV_PMU (* synthesize *)<br/>Unbuffered CommitIfc + GH #75 canon_rank_count + 8,192-Entry accum_seq_pg_rf + 64-Deep token_lookahead"]
        WAG["2. mkWriteAG (* synthesize *)<br/>Ingest Pattern / StopToken / SmallPool / Shuffle / 2D-RT (1 Rule, 100% CF)"]
        RAG["3. mkReadAG (* synthesize *)<br/>Repeat / 64-LA / 256-Head Par / 128-Shuffle / 2D-RT (1 Rule, 100% CF)"]
        VPD["4. mkVPDescriptorCore (* synthesize *)<br/>O(1) 2,048-Entry 4-Way Link-TLB + 0-Write-Port Valid Bitvectors (1 Rule, 100% CF)"]
        RT32["9. mkDiagonalTranspose32Stage (* synthesize *)<br/>16x32 Diagonal Skew Banks + Barrel Rotators (put_beat CF ack_output)"]
    end

    subgraph DOM_B["Reset Domain B — Persistent OoO IO Prefetch Plane (Survives Mode reconfigure)"]
        OOO["5. mkOoOPrefetchAG (* synthesize *)<br/>16 OoO Contexts + Total (K=0) & Total-K Quota + 128-Entry ooo_prev_sram Drop/Rewind + 512 Link-TLB"]
    end

    subgraph DOM_C["Reset Domain C — Persistent Virtual Proxy, Symmetric Bank & Mesh Plane (Survives Mode reconfigure)"]
        VSC["6. mkVirtualSpillClient (* synthesize *)<br/>Self-Describing PageHandle(x,y,vp) Proxy + 1-cc Headroom & RemoteRMW Hazard + Dual-Pop Rings + 48-Slot (32 Mode + 16 IO) RobTag ROB"]
        PBS["7. mkPhysicalTileBankServer (* synthesize *)<br/>BRAM_DUAL_PORT mem_bram (portA=Wr, portB=1-cc Rd) + oc_bram + 1,152 bank_map & BankPageFooter + II=1.0 6-Op AtomicRMWUnit"]
        RTR["8. mkPMUSpillMeshRouter (* synthesize *)<br/>Hole-Aware XY + Canonical XY Spanning-Tree ReqSpace (BFS_DEPTH = 1..64, 0 3^D Storm)"]
    end

    TOP <-->|"peek_step / commit_step"| WAG
    TOP <-->|"peek_issue / commit_issue / on_retire"| RAG
    TOP <-->|"traverse_next / write_slot / refill"| VPD
    TOP <-->|"VTMStreamBeatBits"| RT32
    TOP <-->|"portMode (CH_MODE 0..31)"| VSC
    OOO <-->|"Connectable: portIO (CH_IO 32..47)"| VSC
    VSC <-->|"Connectable: portL (BankHandle 0..1151)"| PBS
    VSC <-->|"Connectable: clientPort"| RTR
    RTR <-->|"Connectable: donorPort <-> portN"| PBS
```

### 3.2 Monotonic Resource Ordering & Deadlock-Freedom DAG ($\Phi \in \{0..8.3\}$)

Every channel/resource wait-for dependency $u \to v$ satisfies $\Phi(u) > \Phi(v)$ strictly, and $\Phi \in \{0..7\}$ plus `CH_IO` persist untouched across Mode `reconfigure`:

```mermaid
flowchart BT
    P0["Phi = 0: Sinks<br/>mem_bram.portA / oc_bram.portA 1-cc Writes, Pre-Reserved rob_data[tag], FreeLists, Autonomous OC Credits"]
    P1["Phi = 1: Non-Blocking 1-cc portB Tagged Read Server & Pre-Credited Lazy Eviction"]
    P2["Phi = 2: Acyclic XY Dealloc & AccumAck Control Meshes"]
    P3["Phi = 3: Donor AtomicRMWUnit (portB Capture -> rg_rmw_merged -> OC Commit)"]
    P4["Phi = 4: Neighbor Tile NoC (LoadResp -> Phi 0, RemoteStore/NocClose -> Phi 0..1, RemoteAccum -> Phi 3)"]
    P5["Phi = 5: Donor Reply Staging Queue (Pre-Reserved Before portB Issue)"]
    P6["Phi = 6: ReqData Mesh & Donor Read Queue"]
    P7["Phi = 7.3..7.0: Canonical XY Spanning-Tree ReqSpace(d=1..D) -> RspSpace(d=D..1) -> Surplus Dealloc(Phi 2)"]
    P80["Phi = 8.0: CH_MODE ROB[0..31] -> mkDiagonalTranspose32Stage -> data_out"]
    P81["Phi = 8.1: Mode Store-Side (canon_rank_count Gate + mode_ready_q[16])"]
    P82["Phi = 8.2: CH_IO ROB[32..47] (Disjoint Ring: !replay -> fifo_data_out; replay -> Phi 8.1)"]
    P83["Phi = 8.3: OoO IO Ingest & Local-Only ooo_prev_sram Tail-Drop -> Phi 0"]

    P1 --> P0
    P2 --> P1
    P3 --> P2
    P4 --> P3
    P5 --> P4
    P6 --> P5
    P7 --> P2
    P81 --> P80
    P81 --> P7
    P81 --> P4
    P82 --> P81
    P83 --> P82
    P83 --> P0
```

### 3.3 Arbitrary-Radius (`BFS_DEPTH = 1..64`) XY Spanning-Tree & Link-TLB / `BankPageFooter` Protocol

```mermaid
sequenceDiagram
    participant AG as mkWriteAG / mkReadAG
    participant TLB as 2,048-Entry Link-TLB (VPDesc) / 512 (OoOAG)
    participant VSC as mkVirtualSpillClient (CH_MODE / CH_IO)
    participant RTR as mkPMUSpillMeshRouter (XY Spanning-Tree)
    participant DNR as Donor mkPhysicalTileBankServer (1..D Hops)

    Note over VSC,DNR: Background Multi-Hop Lease Cushion (mode_ready_q[16] / io_ready_q)
    VSC->>RTR: ReqSpace(d=1) -> Origin fans out {E, W, N, S}
    RTR->>DNR: E/W transit fans out {same X, N, S}; N/S transit fans out {same Y} (<=1 visit/node)
    DNR-->>VSC: RspSpace(Yes: PageHandle={dx, dy, donor_vp}); surplus leases -> XY Dealloc

    Note over AG,DNR: Full-Rate Pipelined Store & In-Band Footer Link (Dual-Pop II = 1.00)
    AG->>TLB: Cache active link (prev_page@7 -> next_page@0) in 2,048-entry 4-way Link-TLB
    AG->>VSC: Same-cycle link_or_seal_page(prev_page -> next_page) + write_slot(next_page@0)
    VSC->>DNR: FIFO-ordered noc_out NocClose/Link + NocData updates Donor BankPageFooter in-band

    Note over AG,DNR: Mega-Stream (> 2,048 Pages = > 16,384 Tiles) 8-Walker Chained Drain (II = 1.000..1.096)
    TLB->>VSC: 8 parallel chained walkers (canon_footer_walkers) prefetch 16-page horizon + 7 lookahead chunks
    VSC->>DNR: Footer-first RemoteFooterPrefetchReq (frame_limit=0, RobTag)
    DNR-->>TLB: BankPageFooter {has_link, next_ref, link_idx, commit_idx, terminal_none} installed ahead of cursor
    AG->>VSC: Continuous 1-req/cc issue_mode_read(slot, RobTag 0..31) across 1..4-hop donors
    DNR-->>VSC: Out-of-order LoadResp(RobTag) -> O(1) rob_data_rf[RobTag] -> In-order 0.912..1.000 tile/cc drain
```

---

## 4. Empirical Verification: CI Functional Parity, Retiling Speed & OoO Prefetch (`24/24` Targets, `100%` PASS)

![CI Verification, Retiling Speed & BF16 OoO Prefetch Throughput](figures/pmu_modular/fig2_ci_retile_ooo_speed.png)

![Official PR #3 RetileTranspose CI Performance & II=1 Verification](figures/pmu_modular/fig7_retile_perf_ci.png)

### 4.1 Complete 24-Target (`34`-Run) CI & Legacy Sweep Summary

| Suite | Target / Benchmark (`TOPMODULE` + `SIM_ARGS`) | Monolith Baseline | Modular 9-`(* synthesize *)` | Speedup / Finding |
| :--- | :--- | :---: | :---: | :--- |
| **Baseline Bug Fix 1 (`S=16` BF16)** | `mkIOPrefetchTwoNeighborsTest` (`3`-PMU alternating W/E ROB) | **FAIL @ `cc=30002`** *(Pre-PR #12: `0.445 t/cc`)* | **PASS (`48,415 cc`, `overlap=1`)** | **`portA` adapter overrun & ack block eliminated (`1.00 t/cc` window)** |
| **Baseline Bug Fix 2 (`S=4`)** | `mkPMUPassthroughSingleStallTest` (1 stall @ tile 64) | **FAIL (`0.446 t/cc` post-stall)** | **PASS (`265 cc`, `1.000 t/cc`)** | **`2.24x` post-stall recovery via `calcModeVtmInflightZero` auto-rearm** |
| **Baseline Bug Fix 3 (`S=16` BF16)** | `mkIOPrefetchGrid2CapacityTest` (`28`-PMU `GRID_N=2` fabric) | **FAIL @ `cc=21025`** (`5,784`t) | **PASS (`6,144`t `D=2` .. `26,624`t `D=8`)** | **`4.60x` held BF16 capacity (`13.00 MiB`) across hole-routed grid** |
| **New Flagship 1 (`S=16` BF16)** | `mkIOPmuTotalAndMinusKPrefetchTest` (`+total-k0` & `+minus-k-ooo-removal`) | *New capability* | **2/2 PASS (`15,668` / `18,102 cc`)** | **`2,048/2,048` (`100%`) `Total` fill + exact `1,792` `Total-K` plateau & `rewind=1`** |
| **New Flagship 2 (`BFS_DEPTH=4`)** | `mkPMUMultiHopDepth4SpillTest` (`576` pg > `512` TLB, single & `+repeat2`) | *Bounded to `D <= 2`* | **2/2 PASS (`19,830` / `30,132 cc`)** | **`wr_cycles = 4,608` (`1.000 tile/cc`!), `120` / `414` automatic footer refills** |
| **PR #3 Retile CI (`S=4`)** | `mkPMURetileTransposeTest` (all 16 phases + `11/11` edge gates) | **PASS** (`56 / 13 / 12 / 662 / 278 cc`) | **PASS (`52 / 10 / 9 / 731 / 286 cc`)** | **`gaps_gt1 = 0` (`II = 1.00`, `256 elem/cc` steady), `1.08x–1.33x` short latency** |
| **PR #3 MoE Ablation (`S=4`)** | `mkPMUMoEAblationTest` (`16 x 2048` = `32,768` elem) | `2,056 -> 278 cc` (`7.40x`) | **`2,053 -> 286 cc` (`7.18x`)** | **`15.96 -> 114.57 elem/cc` E2E (`256 elem/cc` steady)** |
| **Neighbor Retile (`S=4`)** | `mkPMUNeighborRetileTest` (L2B, `4,096`t, `~1,936` remote) | `12,948 cc` (`0.316 t/cc` E2E) | **PASS (`9,081 cc`, `0.451 t/cc`)** | **`1.43x` E2E (`1.41x` Wr `0.698 t/cc`, `1.42x` Rd `0.653 t/cc`)** |
| **Neighbor Retile (`S=4`)** | `mkPMUNeighborRetileB2LTest` (B2L, `4,096`t, `~1,936` remote) | `12,629 cc` (`0.324 t/cc` E2E) | **PASS (`9,378 cc`, `0.437 t/cc`)** | **`1.35x` E2E (`1.37x` Wr `0.697 t/cc`, `1.30x` Rd `0.622 t/cc`)** |
| **Neighbor Repeat (`S=4`)** | `mkPMUNeighborRepeatProfileTest +mesh` (`3`-PMU, `20,480`t, `12,288` rem) | `49,532 cc` (`0.413 t/cc` E2E) | **PASS (`36,779 cc`, `0.557 t/cc`)** | **`1.35x` E2E speedup across 1-hop & 2-hop donors** |
| **Neighbor Spill (`S=4`)** | `mkPMUNeighborSpillProfileTest` (`+local` / `+mesh` `1,800`t) | `13,816` / `14,971 cc` | **PASS (`13,040` / `14,224 cc`)** | **`1.06x` / `1.05x` faster E2E** |
| **Shuffle Neighbor (`S=4`)** | `mkPMUShuffleNeighborTest` (`throughput_f1_n32` / `row_spill_b8`) | **PASS** (`1,694` / `13,013 cc`) | **PASS (`844` / `9,028 cc`)** | **`100%` neighbor-spilled `1,024 -> 2,048` bucket drain verified** |
| **PR #2 OoO Prefetch (`S=16` BF16)** | `mkIOPmuOOOPrefetchTest` (delayed-B OoO / `+no-delay` in-order) | `3,238` / `3,238 cc` | **PASS (`3,055` / `2,508 cc`)** | **`1.06x` / `1.29x` faster (`1.000 tile/cc` per context)** |
| **PR #2 Order-0 Reserve (`S=16` BF16)** | `mkIOPmuNonPrefetchOrder0Test` (default / `+delayed-order0` / `+cross-ctx`) | `3,893` / `5,392` / `3,261 cc` | **PASS (`3,343` / `4,775` / `2,878 cc`)** | **`1.16x` / `1.13x` / `1.13x` faster (`25%` reserve + `rewind=1`)** |
| **Legacy Storage Sweep (`S=4`)** | `run_storage_throughput.py` (`18` configs x `3` epochs = `54` runs) | `18/18 PASS` (`38.73 s` wall) | **`18/18 PASS` (`16.09 s` wall)** | **Dual-pop `ordinary-n9..n256` `+0.4%` to `+10.6%` > Base; `2.41x` faster sim** |
| **Legacy SmallAccum CI (`S=4`)** | `run_pmu_small_accum.py` (`94` cases x `3` epochs = `282` runs) | `87/94 PASS` (`0.556 t/cc` pooled) | **`94/94 PASS` (`1.000 t/cc` pooled)** | **`100%` pass rate (`1.80x` mean / up to `3.27x` input speedup)** |
| **Core Unit & Retirement (`S=4`)** | `BSVPMUTest`, `MultiSet`, `StorageLimit`, `ReleaseOnET`, `AccumEndRet`, `ParEndRet`, `SmallPoolShare`, `FifoContexts`, `FifoSatReplay`, `PTCutthrough` | **10/10 PASS** | **10/10 PASS** | **Full functional & framing parity across all modes** |

---

## 5. Multi-Hop Neighbor Capacity (`BFS_DEPTH = 1..8`), Fill & Drain Bandwidth, and Initiation Interval (`II`)

![Multi-Hop Neighbor Spill: Max Reachable Capacity & Full-Capacity Write/Read Throughput](figures/pmu_modular/fig3_max_neighbor_capacity_and_rw_speed.png)

![PMU Fill & Drain Bandwidth and Initiation Interval (II) Across Local SRAM + Multi-Hop Neighbor Spill](figures/pmu_modular/fig9_pmu_fill_drain_bandwidth_ii.png)

### 5.1 `9x9` 2D PMU Mesh (`81` PMUs, Hot Center `(4,4)`, `0` Off-Chip Credits, `+probe` Verified)

Each PMU provides `128` SRAM pages = `1,024` tiles (`0.50 MiB` at BF16 `512 B/tile`). Every modular configuration fills **100.0% of all $1 + 2D(D+1)$ reachable PMUs**, holds all tiles resident simultaneously with `0` off-chip accesses, drains 100% back with payload verification, and asserts `offchip_write_credit_wanted` on the exact `(N_max + 1)`-th tile:

| Architecture & `BFS_DEPTH` | Active Donors (Total PMUs) | Max Resident Pages | Max Resident Tiles (`+probe` Exact) | BF16 SRAM Pool (`MiB`) | Per-Hop Tile Distribution (`Local / H1 / H2 / H3 / H4`) | Link-TLB Footer Refills (`2,048`-Entry TLB) |
| :--- | :---: | :---: | :---: | :---: | :--- | :---: |
| **Monolith (`D=1` eq., `cap5120`)** | `5` (`6`) | `640` | `5,120` | `2.50 MiB` | `1,024 / 4,072 / 24 / 0 / 0` | n/a (local `v2p`) |
| **Monolith (`D=2` Max `+probe`)** | `13` (`14`) | **`1,121` (VP Ceiling)** | **`8,968` (VP Ceiling)** | **`4.38 MiB`** | `1,024 / 4,080 / 3,856 / 8 / 0` *(strands `4,344` `D=2` tiles)* | n/a (`vp_freelist[1152]` limit) |
| **Monolith (`D=3, 4`)** | *Bounded to `D<=2`* | *`<= 1,121`* | *`<= 8,968`* | *`<= 4.38 MiB`* | *`UInt#(2)` depth + non-tree flood + `1,152`-VP ceiling* | — |
| **Modular 9-Synth (`D=1`)** | **`4` (`5`)** | **`640`** | **`5,120` (`100%`)** | **`2.50 MiB`** | `1,024 / 4,096 / 0 / 0 / 0` | **`0`** (`640 <= 2,048` TLB) |
| **Modular 9-Synth (`D=2`)** | **`12` (`13`)** | **`1,664` (`1.48x`)** | **`13,312` (`100%`)** | **`6.50 MiB`** | `1,024 / 4,096 / 8,192 / 0 / 0` | **`0`** (`1,664 <= 2,048` TLB) |
| **Modular 9-Synth (`D=3`)** | **`24` (`25`)** | **`3,200` (`2.85x`)** | **`25,600` (`100%`)** | **`12.50 MiB`** | `1,024 / 4,096 / 8,192 / 12,288 / 0` | `2,304` (`1.56x` TLB) |
| **Modular 9-Synth (`D=4`)** | **`40` (`41`)** | **`5,248` (`4.68x`)** | **`41,984` (`100%`)** | **`20.50 MiB`** | `1,024 / 4,096 / 8,192 / 12,288 / 16,384` | `6,400` (`2.56x` TLB) |

### 5.2 Sustained Fill (`Auffüllen`) & Drain (`Leeren`) Bandwidth and Initiation Interval (`II`) Across Buffered Capacities (`512 -> 41,984` Tiles)

Measured cycle-accurately in Bluesim (`mkPMUMeshFillDrainIIBench` on the `9x9` 2D Mesh with `D = 4` and `mkPMULinearFillDrainIIBench` on the `5x1` 1D Chain, `0` off-chip credits, 100% Fill $\to$ Hold $\to$ 100% Drain, $\text{II} = \text{phase\_cycles} / \text{tiles} = 1 / \text{BW}$, BF16 bandwidth at `1 GHz` = $\text{BW} \times 512\text{ GB/s}$). Combining the **32-slot `CH_MODE` ROB** ($\text{RTT}_{1..4\text{ hops}} \le 32$), **8-walker parallel chained Link-TLB footer prefetching**, **footer-first `mesh_req_data_q` arbitration**, and **non-SRAM chunk-tail un-gating** keeps **Drain-II between `1.000` and `1.096` all the way out to `41,984` tiles (`20.50 MiB` BF16 across `41` PMUs)**:

| Buffered Tiles `N` (`BF16 MiB`, Active PMUs) | Old Monolith Fill BW (`II`) | **Modular 9-Synth Fill BW (`II`)** | Old Monolith Drain BW (`II`) | **Modular 9-Synth Drain BW (`II`)** | Speedup (`Fill` / `Drain`) & Micro-Architectural Regime |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **`512` (`0.25 MiB`, `1` Local PMU)** | `1.000 t/cc` (`II = 1.000`) | **`1.000 t/cc` / `512 GB/s` (`II = 1.000`)** | `1.000 t/cc` (`II = 1.000`) | **`1.000 t/cc` / `512 GB/s` (`II = 1.000`)** | **`0` gaps (`wr_cycles = rd_cycles = 512`)** |
| **`1,024` (`0.50 MiB`, `1` Local PMU `100%`)** | `1.000 t/cc` (`II = 1.000`) | **`1.000 t/cc` / `512 GB/s` (`II = 1.000`)** | `1.000 t/cc` (`II = 1.000`) | **`1.000 t/cc` / `512 GB/s` (`II = 1.000`)** | **100% local SRAM saturation at exact `II = 1.000`** |
| **`2,560` (`1.25 MiB`, `5` PMUs, Hop 1)** | `0.690 t/cc` (`II = 1.449`) | **`0.940 t/cc` / `481 GB/s` (`II = 1.064`)** | `0.572 t/cc` (`II = 1.749`) | **`0.996 t/cc` / `510 GB/s` (`II = 1.004`)** | **`1.36x` Fill / `1.74x` Drain** (`1` single transition gap!) |
| **`5,120` (`2.50 MiB`, `5` PMUs = full `D=1`)** | `0.625 t/cc` (`II = 1.599`) | **`0.920 t/cc` / `471 GB/s` (`II = 1.087`)** | `0.500 t/cc` (`II = 2.001`) | **`0.998 t/cc` / `511 GB/s` (`II = 1.002`)** | **`1.47x` Fill / `2.00x` Drain** (`1` gap across `5,120` tiles!) |
| **`8,192` (`4.00 MiB`, `9` PMUs, Hop 1..2)** | `0.605 t/cc` (`II = 1.652`) | **`0.913 t/cc` / `468 GB/s` (`II = 1.095`)** | `0.447 t/cc` (`II = 2.235`) | **`0.998 t/cc` / `511 GB/s` (`II = 1.002`)** | **`1.51x` Fill / `2.23x` Drain** (`2` gaps across `8,192` tiles!) |
| **`8,960` (`4.38 MiB`, Old PMU `8,968` Wall)** | `0.602 t/cc` (`II = 1.662`) | **`0.912 t/cc` / `467 GB/s` (`II = 1.096`)** | `0.441 t/cc` (`II = 2.268`) | **`0.998 t/cc` / `511 GB/s` (`II = 1.002`)** | **`1.52x` Fill / `2.26x` Drain** (Old PMU fails above `8,968`) |
| **`13,312` (`6.50 MiB`, `13` PMUs = full `D=2`)** | *FAIL (`> 8,968` VP wall)* | **`0.909 t/cc` / `465 GB/s` (`II = 1.101`)** | *FAIL (`> 8,968` VP wall)* | **`0.996 t/cc` / `510 GB/s` (`II = 1.004`)** | **Full `D=2` diamond drains at `99.6%` of `II = 1.000` line rate!** |
| **`16,384` (`8.00 MiB`, `17` PMUs = `2,048` TLB)** | *FAIL (`> 8,968` VP wall)* | **`0.886 t/cc` / `454 GB/s` (`II = 1.128`)** | *FAIL (`> 8,968` VP wall)* | **`0.975 t/cc` / `499 GB/s` (`II = 1.026`)** | **Full `2,048`-page Link-TLB drains at `II = 1.026` (`500 GB/s`)** |
| **`25,600` (`12.50 MiB`, `25` PMUs = full `D=3`)** | *Bounded to `D<=2`* | **`0.616 t/cc` / `315 GB/s` (`II = 1.623`)** | *Bounded to `D<=2`* | **`0.939 t/cc` / `481 GB/s` (`II = 1.065`)** | **8-walker chained footer prefetch hides 3-hop cold-TLB RTT!** |
| **`30,720` (`15.00 MiB`, `31` PMUs, Hop 1..4)** | *Bounded to `D<=2`* | **`0.555 t/cc` / `284 GB/s` (`II = 1.800`)** | *Bounded to `D<=2`* | **`0.928 t/cc` / `475 GB/s` (`II = 1.077`)** | **Matches default `PMU_BFS_DEPTH = 6` `4x4` fabric pool** |
| **`41,984` (`20.50 MiB`, `41` PMUs = full `D=4`)** | *Bounded to `D<=2`* | **`0.491 t/cc` / `251 GB/s` (`II = 2.038`)** | *Bounded to `D<=2`* | **`0.912 t/cc` / `467 GB/s` (`II = 1.096`)** | **`4.68x` Old max capacity at `II_drain = 1.096` (`9/8` flit roofline!)** |

### 5.3 `5x1` 1D Multi-Hop Chain (100% Physical Saturation) & Production `28`-PMU `GRID_N=2` BF16 Fabric

| Topology & `BFS_DEPTH` | Resident Pages / Tiles (`BF16 MiB`) | Monolith Fill (`II`) | **Modular Fill (`II`)** | Monolith Drain (`II`) | **Modular Drain (`II`)** | Gain / Status |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| **`5x1` Chain `D=1` (100% of 2 PMUs)** | `256` pg / `2,048`t (`1.00 MiB`) | `0.711 t/cc` (`1.406`) | **`0.792 t/cc` (`II = 1.262`)** | `0.615 t/cc` (`1.625`) | **`0.995 t/cc` (`II = 1.005`)** | **`1.11x` Fill / `1.62x` Drain (`1` gap)** |
| **`5x1` Chain `D=2` (100% of 3 PMUs)** | `384` pg / `3,072`t (`1.50 MiB`) | `0.661 t/cc` (`1.512`) | `0.569 t/cc` (`II = 1.758`) | `0.511 t/cc` (`1.958`) | **`0.995 t/cc` (`II = 1.005`)** | **`1.95x` faster 2-hop Drain (`2` gaps)** |
| **`5x1` Chain `D=3` (100% of 4 PMUs)** | `512` pg / `4,096`t (`2.00 MiB`) | *Bounded to `D<=2`* | **`0.437 t/cc` (`II = 2.287`)** | *Bounded to `D<=2`* | **`0.996 t/cc` (`II = 1.004`)** | **New 3-hop (`II_drain = 1.004`, `3` gaps)** |
| **`5x1` Chain `D=4` (100% of 5 PMUs)** | `640` pg / `5,120`t (`2.50 MiB`) | *Bounded to `D<=2`* | **`0.353 t/cc` (`II = 2.830`)** *(1.000 buf)* | *Bounded to `D<=2`* | **`0.996 t/cc` (`II = 1.004`)** | **New 4-hop (`II_drain = 1.004`, `4` gaps)** |
| **`GRID_N=2` `28`-PMU BF16 (`D=2 / 4 / 8`)** | `768` / `1,920` / **`3,328` pg (`13.00 MiB`)** | *FAIL @ `cc=21025` (`2.82 MiB`)* | **PASS (`6,144` / `15,360` / `26,624`t)** | — | — | **`4.60x` production BF16 capacity** |

---

## 6. Bluesim Simulation Speed (`kHz`), `bsc` Elaboration Speed & Memory Footprint

![Bluesim Simulation Speed, bsc Compile Speed & Artifact Footprint](figures/pmu_modular/fig4_bluesim_and_bsc_compile_speed.png)

Decomposing the single `199–211 MB` `mkSynthBSV_PMU.cxx` file into 9 compact synthesized C++ units shrinks `-O2` C++ compile+link time from **`300–391 s`** (`5–6.5 minutes`) down to **`2.24–9.92 s` (`33x–149.8x` faster)**, making `-O2` Bluesim practical for interactive development while accelerating multi-run CI sweeps by **`1.40x–2.41x`** (`3.70x` on `repeat-n128`):

| Build / Simulation Velocity Metric | Monolith Baseline | Modular 9-`(* synthesize *)` | Measured Improvement |
| :--- | :---: | :---: | :---: |
| **Cold `S=4` `bsc` Elaboration (`real` / Peak RSS)** | `80.72 s` / `2.42 GB` | **`43.65 s` / `1.08 GB`** | **`1.85x` faster / `2.24x` lower RSS** |
| **Cold `S=16` BF16 IO-Group `bsc` Elaboration (`real` / RSS)** | `447.97 s` / `3.10 GB` | **`261.60 s` / `2.82 GB`** *(incl. SCU group)* | **`1.71x` faster full IO group** |
| **Single-Module SMU Incremental `bsc -u` (`S=4` / `S=16`)** | `80.72 s` / `447.97 s` *(rebuilds all)* | **`7.40–12.50 s`** *(rebuilds 1–2 modules)* | **`10.9x–35.8x` faster edit-compile** |
| **Cold `-O0` C++ Compile+Link (`S=4` / `S=16` BF16)** | `46.66 s` (`2.69 GB`) / `53.83 s` (`2.62 GB`) | **`8.14 s` (`0.47 GB`) / `17.46 s` (`1.06 GB`)** | **`5.73x` / `3.08x` faster (`2.5–5.7x` lower RSS)** |
| **Cold / Incr `-O2` C++ Compile+Link (`S=4` / `S=16` BF16)** | `390.99 s` / `345.07 s` (`3.34 GB`) | **`~15–22 s` cold / `2.24–9.92 s` incr** | **`15.7–26x` cold / `33–149.8x` incr faster** |
| **PMU Elaborated `.ba` / `.cxx` / `-O2` `.o` Totals (`S=4`)** | `22.31 MB` / `199.21 MB` / `43.59 MB` | **`5.88 MB` / `9.77 MB` / `2.53 MB`** | **`3.79x` `.ba` / `20.39x` `.cxx` / `17.26x` `.o`** |
| **PMU Elaborated `.ba` / `.cxx` / `-O2` `.o` Totals (`S=16` BF16)** | `22.73 MB` / `211.42 MB` / `44.34 MB` | **`5.89 MB` / `53.56 MB` / `3.11 MB`** | **`3.86x` `.ba` / `3.95x` `.cxx` / `14.27x` `.o`** |
| **Bluesim CPU Speed (`MoEAblation` `S=4`: Base `-O0` / `-O2` vs Mod `-O2`)** | `20.44 kHz` (`-O0`) / `46.05 kHz` (`-O2`) | **`52.03 kHz` (`-O2`, `2.24 s` link)** | **`2.55x` vs default `-O0` / `1.13x` vs `-O2`** |
| **Bluesim CPU Speed (`S=16` BF16: `TwoNeighbors` / `Order0` / `StorageTp`)** | `9.18` / `8.37` / `16.84 kHz` (default `-O0`) | **`18.00` / `14.85` / `27.05 kHz` (`-O2`)** | **`1.96x` / `1.77x` / `1.61x` faster vs default `-O0`** |
| **Multi-Run CI Wall-Clock (`54`-Run Storage / `282`-Run SmallAccum `-O2`)** | `38.73 s` / `34.07 s` | **`16.09 s` / `24.36 s`** | **`2.41x` (`3.70x` `repeat-n128`) / `1.40x` faster** |

---

## 7. Synthesized BF16 (`4,096b` Tile) Hardware State Audit & All 7 `.sched` Code-Beauty Metrics

![Empirical BF16 Synthesized State Primitives, BRAM Invariance & Pool Leverage](figures/pmu_modular/fig5_hardware_area_bf16.png)

![All 7 Empirical .sched & _conflict.dot RTL Code-Beauty Metrics](figures/pmu_modular/fig6_rtl_code_beauty_7metrics.png)

### 7.1 Per-Module Source Complexity, `.sched` / `_conflict.dot` Forensics & BF16 (`4,096b`) State Primitives

| File / Synthesized Module | Total / Active Code LOC | Elab Rules / Methods | Non-`CF` Pairs (`Hard C` / `Seq SB`) | Overall / Method `CF-Ratio` | `CAN_FIRE` Max / Rule Mean (AST Lits) | Rule Write Fan-In (Max / Mean / `>1%`) | Urgency Pragmas | Discrete Regs (`Count` / `Bits`) | LUTRAM / On-Chip BRAM (`KiB`) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Monolith `BSV_PMU` + `mkSynthBSV_PMU`** | **`13,987` / `10,522`** | **`291` (`270` ROB) / `78`** | **`3,769` (`1,966 C` / `1,803 SB`)** | **`94.45%` / `86.35%`** | **`16,279` / `159.4`** | **`35` / `6.13` (`82.9%`)** | **`203`** | **`877` / `69,077 b`** *(+`167.4 Kb` FIFO)* | **`30.14` / `515.50 KiB`** *(+2 Link BRAMs)* |
| `PMUModularIfcs.bsv` + `PMUPatternCore.bsv` | `1,364` / `1,082` | *(types + `Connectable`)* | — | — | — | — | **`0`** | *(monomorphic boundary glue)* | — |
| `1. mkPhysicalTileBankServer` | `1,607` / `1,410` | `11` / `49` | `79` (`1 C` / `78 SB`) | `95.54%` / **`98.89%`** | `43` / `10.27` | **`2` / `1.04` (`3.9%`)** | **`0`** | `82` / `32,585 b` | `33.55` / **`513.12 KiB`** *(0 Link BRAMs)* |
| `2. mkPMUSpillMeshRouter` | `789` / `664` | `7` / `71` | `11` (`0 C` / `11 SB`) | `99.63%` / **`99.72%`** | `15` / `6.00` | **`2` / `1.03` (`2.9%`)** | **`0`** | `36` / `401 b` | `0.00` / `0.00 KiB` |
| `3. mkVirtualSpillClient` | `1,475` / `1,284` | `7` / `85` | `80` (`1 C` / `79 SB`) | `98.09%` / **`99.13%`** | `33` / `11.29` | **`2` / `1.03` (`3.3%`)** | **`0`** | `188` / `69,480 b` *(incl. 2-wr rings)* | `24.06` *(48-slot `RAM64` ROB)* / `0.00 KiB` |
| `4. mkOoOPrefetchAG` | `891` / `729` | `5` / `52` | `28` (`0 C` / `28 SB`) | `98.25%` / **`99.32%`** | `8` / `4.60` | **`2` / `1.01` (`1.2%`)** | **`0`** | `199` / `3,337 b` | `5.12` *(512-TLB + ctx)* / `0.00 KiB` |
| `5. mkVPDescriptorCore` | `425` / `347` | `1` / `8` | `7` (`0 C` / `7 SB`) | `80.56%` / **`100.00%`** | `7` / `7.00` | **`1` / `1.00` (`0.0%`)** | **`0`** | `4` / `76 b` | `4.97` *(4-way 512-TLB)* / `0.00 KiB` |
| `6. mkWriteAG` | `963` / `851` | `1` / `8` | `4` (`0 C` / `4 SB`) | `88.89%` / **`100.00%`** | `3` / `3.00` | **`1` / `1.00` (`0.0%`)** | **`0`** | `43` / `5,131 b` *(incl. `rg_small_sum`)* | `1.03` / `0.00 KiB` |
| `7. mkReadAG` | `1,207` / `1,030` | `1` / `14` | `10` (`0 C` / `10 SB`) | `90.48%` / **`100.00%`** | `12` / `12.00` | **`1` / `1.00` (`0.0%`)** | **`0`** | `67` / `1,714 b` | `2.37` *(256-head Par)* / `0.00 KiB` |
| `8. mkDiagonalTranspose32Stage` | `462` / `345` | `6` / `8` | `12` (`0 C` / `12 SB`) | `86.81%` / **`100.00%`** | `9` / `6.00` | **`3` / `1.27` (`18.2%`)** | **`0`** | `21` / `167 b` | `17.06` *(`16x32` skew)* / `0.00 KiB` |
| `9. mkSynthBSV_PMU` (`BSV_PMU` + `Synth`) | `3,107` / `2,642` | `85` / `91` | `199` (`16 C` / `183 SB`) | `98.71%` / **`99.85%`** | `133` / `6.51` | **`4` / `1.48` (`33.7%`)** | **`1`** | `73` / `1,135 b` | `25.13` *(incl. `8,192` `accum_seq_pg_rf`)* / `0.00 KiB` |
| **Modular 9-`(* synthesize *)` Aggregate** | **`12,290` / `10,384` (`-12.1%`)** | **`124` (`39` core 8, $\sum R^2 = 7,508$)** | **`430` (`18 C` / `412 SB`)** | **`98.36%` / `99.49%`** | **`133` max (`3–12.0` mean)** | **`1–4` max (`1.00–1.48` mean)** | **`1` (`-99.5%`)** | **`713` (`-18.7%`) / `113,742 b`** | **`105.27` / `513.12 KiB` (`-2` Link BRAMs)** |

### 7.2 Seven RTL / Bluespec Code-Beauty Metrics (`Before` vs. `After`)

| # | RTL / Bluespec Code-Organization Metric | Monolith Baseline (`BSV_PMU` + `SynthBSV_PMU`) | Modular 9-`(* synthesize *)` PMU | Delta / Reduction | Improvement Factor |
| :-: | :--- | :--- | :--- | :---: | :---: |
| **1a** | **Pairwise Conflict Counts & Method `CF-Ratio`** (`_conflict.dot`) | `3,769` non-`CF` (`1,966` hard `C`); `86.35%` method `CF` (`410` non-`CF`) | **`430` non-`CF` (`18` hard `C`); `99.49%` method `CF` (`0` hard `C` on methods)** | `-88.6%` non-`CF` / `-99.1%` hard `C` | **`109.2x` fewer hard `C` (`8.77x` all non-`CF`)** |
| **1b** | **Manual Urgency / Preemption Pragmas** | `203` (`194` `preempts` + `9` `descending_urgency`) | **`1` `descending_urgency` (`0` `preempts` anywhere; `0` pragmas in core 8)** | `-202` pragmas (`-99.5%`) | **`203.0x` reduction (`0` in core 8)** |
| **1c** | **Compiler Rule-Split Factor & Schedule Warnings** | `15` compiler-split rules (`12`-way `phase7_store`), `54` `G0036` | **`0` compiler-split rules (`1x` across all 9 modules), `0` `G0036`/`G0021`/`G0045`** | `-100%` rule splits & `G0036` | **`15.0x` (`12x` store split -> `1x`)** |
| **2** | **`CAN_FIRE` / `RDY` Guard AST Complexity** (`.sched`) | Max **`16,279`** AST literals (`7,378` bool ops); Rule mean **`159.4`** | Max **`133`** AST literals (`43` in core 8; `25` bool ops); Rule mean **`3.0–12.0`** (`6.51` top) | `-99.18%` max / `-95.9%` mean | **`122.4x` max (`295x` bool ops) / `24.5x` mean** |
| **3** | **Per-State-Element Rule Write Fan-In** | Max **`35`** writers (`82.9%` of `966` states have `>1` writer); Mean **`6.13`** | Max **`4`** (`1` in `VPDesc`/`WriteAG`/`ReadAG`; `2` in all 4 VSM modules); Mean **`1.00–1.48`** | `-88.6%` max (`0–4% >1` in 7/9 mods) | **`8.75x` max (`17.5x–35x` in core 7 mods)** |
| **4** | **Intra-Cycle Wire Encapsulation** | `138` explicit wires (`106` `BSV_PMU` + `32` `Synth`), cross-boundary refund wires | **`63` local top wires, `0` in `MeshRouter`, `3–18` strictly local in child engines (`0` cross-boundary `RWire`)** | `-100%` cross-boundary rule wires | **100% loop-free `(* synthesize *)` ports** |
| **5 & 6** | **Module Depth & Single-Source-of-Truth Consolidation** | `BSV_PMU.bsv` `9,850` code LOC, wrapper depth `0.66`, `6` page tables, `5` repair flags | **`BSV_PMU.bsv` `1,918` code LOC (`-80.5%`), 9 deep modules, `1` `bank_map`, `0` cooldown/repair flags** | `-7,932` core LOC / `-5` shadow tables | **`5.14x` leaner core integrator** |
| **7** | **On-Chip SRAM Invariance, Schedule Matrix $\sum R_i^2$ & Pool Leverage** | `512 KiB` SRAM + `2` Link BRAMs (`877` Regs), $\sum R^2 = 84,681$, `<= 4.38 MiB` pool | **`512 KiB` SRAM + `0` Link BRAMs (`713` Regs, `-18.7%`), $\sum R_i^2 = 7,508` (`283` core 8), `20.50 MiB` (`D=4`)** | `-2` BRAMs (`-100%`), `-91.1%` $\sum R^2$ | **`11.28x` (`299.2x` core 8) matrix / `4.68x` pool** |


---

## 8. Full-Fabric Internal Self-Loop PMU Throughput Sweep (`160 / 160` Points Across 16 Panels, Overlaid vs. Old Monolith PMU)

To validate full-system fabric integration across every PMU operating mode — including **multi-bucket `Shuffle` (`Tag_Shuffle`) under cross-seam neighbor spilling** and **all three `Tag_RetileTranspose` modes (`RetileStreamify`, `AccumRetile`, `RetileTranspose`)** — we executed the extended **`monolithic-n4-4x4` (`4x4` DAM fabric, `GRID_N=1`, `hybrid` transport, `1`-bit scalar lanes)** internal self-loop throughput sweep (`hardware/membench.py` + `hardware/test/run_throughput_sweep.py` + `hardware/test/plot_selfloop.py`). Figure 8 overlays all **`160 / 160` Modular 9-Synth PMU points** (solid bold squares) directly against the **`160 / 160` Old Monolithic PMU points** (dashed open circles: `chiplet-main` `c499063ac` for Panels 1–12 + `pr/pmu-retile-transpose` `5a95dbce0` for Panels 13–16) and the **`100 / 100` historical Issue #33 reference `89129161`** (dotted open triangles).

![Full-Fabric Self-Loop PMU Throughput Sweep (160/160 PASS, Modular 9-Synth vs. Old Monolith PMU)](figures/pmu_modular/fig8_issue33_selfloop_throughput.png)

### 8.1 Before (`Old Monolith PMU` & `Issue #33 Ref 89129161`) vs. After (`Modular 9-Synth PMU`) Summary

| Mode (Primary Port) | `storage_limit` | `N = 2..512` On-Chip / Mid Regime (`Modular` vs `Old PMU`) | `N = 1024` Spilling / Large Regime (`Modular` vs `Old PMU`) | Key Finding |
| :--- | :---: | :--- | :--- | :--- |
| **Bufferize (`baseline`, Store / Read)** | `2` | **`1.000 / 0.985..1.000` (`N=2..8`)**; **`0.972 -> 0.999`** vs Old `0.923 -> 0.997` (`N=16..512`) | **`0.968 / 0.966` (`35,025 cc`)** vs Old `0.965 / 0.963` & Issue #33 `0.491 / 0.403` | **`1.000` Store on `N=2..8`, exceeds Old Monolith across all `N=16..1024`, `2.40x` Read vs Issue #33 @ `N=1024`** |
| **Bufferize (`baseline`, Store / Read)** | `20` | **`1.000 / 0.985` (`N=2`), `1.000 / 1.000` exact across `N=4..512`** (`0` spills) | **`0.975 / 0.969` (`34,910 cc`)** vs Old **`0.860 / 0.821`** (`40,988 cc`) & Issue #33 `0.491 / 0.403` | **Matches Old `1.000` line-rate on `N=2..512` and beats Old Monolith by `+13.4% / +18.0%` at `N=1024`** |
| **Scalar Accum (`accum_chunk`, Store)** | `2` | **`1.000` (`N=2..8`, vs Old `0.877` @ `N=2`)**; **`0.903 -> 0.997`** vs Old `0.846 -> 0.994` (`N=16..512`) | **`0.9983` (`32,908 cc`)** vs Old `0.9972` (`32,933 cc`) | **Matches or exceeds Old Monolith & Issue #33 at every single `N = 2..1024`** |
| **Scalar Accum (`accum_chunk`, Store)** | `20` | **`1.000` exact (`N=2..8`)**; **`0.903 -> 0.997`** vs Old `0.846 -> 0.994` (`N=16..512`) | **`0.9983` (`32,908 cc`)** vs Old `0.9972` (`32,933 cc`) | **`1.000` Store on `N=2..8` (matching Old) and strictly higher Store across `N=16..1024`** |
| **Grouped Accum (`accum_group`, Store)** | `2` | **`0.928 / 0.948 / 0.973` (`N=2/4/8`)** vs Old `0.753 / 0.859 / 0.924`; **`0.985 -> 1.000`** (`N=16..512`) | **`0.976 / 0.268` (`34,678 cc`)** vs Issue #33 `0.971 / 0.266` (`35,448 cc`) | **Beats Old Monolith by `+17.5%` at `N=2` and across all `N=2..512`** |
| **Grouped Accum (`accum_group`, Store)** | `20` | **`0.928 / 0.948 / 0.973` (`N=2/4/8`)** vs Old `0.753 / 0.859 / 0.924`; **`0.985 -> 1.000`** (`N=16..512`) | **`0.976 / 0.268` (`34,678 cc`)** vs Issue #33 `0.971 / 0.266` (`35,448 cc`) | **Beats Old Monolith by `+17.5%` at `N=2` and across all `N=2..512`** |
| **Repeat `4x` (`repeat`, Read)** | `2` | **`1.000` Read (`N=2..256`)**; **`0.986`** @ `N=512` | **`0.257 / 0.981` (`134,690 cc`)** vs Old `0.168 / 0.639` (`206,218 cc`) & Issue #33 `0.081 / 0.273` | **`1.54x` faster Read than Old Monolith (`3.59x` vs Issue #33, `> 0.98` across all `N=2..1024`)** |
| **Repeat `4x` (`repeat`, Read)** | `20` | **`1.000` Read (`N=2..32`)**; **`0.976 / 0.959 / 0.958 / 0.970` (`N=64..512`)** vs Old `0.869 / 0.657 / 0.529 / 0.420` | **`0.478 / 0.956` (`138,226 cc`)** vs Old **`0.266 / 0.243` (`540,585 cc`)** | **`32`-slot `CH_MODE` ROB + `8`-walker prefetch + `D=6` sustain `>= 0.956` Read (`3.94x` faster than Old Monolith @ `N=1024`!)** |
| **Passthrough (`passthrough`, Store / Read)** | `2` & `20` | **`1.000 / 1.000` exact** (`N=2..512`, `0` spills) | **`1.000 / 1.000` exact** (`32,853 cc`, `0` spills) | **20 / 20 points sustain `1.000 / 1.000`** exact line rate |
| **Retile L2B (`retile_l2b`, Store / Read)** | `20` | `N=128..512`: **`0.944..0.892 / 0.942..0.905`** vs Old `0.674..0.523 / 0.643..0.495` | **`0.903 / 0.913` (`40,790 cc`)** vs Old **`0.508 / 0.491` (`73,584 cc`)** & Issue #33 `0.290 / 0.240` | **Stays `> 0.90` at `N=1024`: `1.86x` faster Read than Old Monolith (`3.80x` vs Issue #33)** |
| **Retile B2L (`retile_b2l`, Store / Read)** | `20` | `N=128..512`: **`0.936..0.893 / 0.882..0.906`** vs Old `0.678..0.526 / 0.623..0.492` | **`0.899 / 0.907` (`41,009 cc`)** vs Old **`0.506 / 0.492` (`73,427 cc`)** & Issue #33 `0.291 / 0.241` | **Exceeds Old Monolith at all `N=2..1024` (`1.84x` faster Read @ `N=1024`, `3.76x` vs Issue #33)** |
| **Shuffle (`shuffle`, Multi-Bucket + Neighbor Spill)** | `20` | `N=2..128`: **`0.533..0.791` Store** vs Old `0.500..0.771`; **Spill `N=256 / 512`: `0.780 / 0.974` & `0.745 / 0.979`** vs Old `0.665 / 0.810` & `0.515 / 0.570` | **`0.639 / 0.987` (`11,789 cc`)** vs Old **`0.481 / 0.461` (`19,779 cc`)** | **`1.45x` Store / `1.72x` Read @ `N=512` and `1.33x` Store / `2.14x` Read (`0.987`!) @ `N=1024` after cross-seam neighbor spill** |
| **RetileStreamify (`retile_streamify`, `SplitRows 16->8`)** | `20` | `N=2`: **`1.000 / 1.000`** vs Old `0.985 / 1.000`; `N=4..8`: **`1.000` Read**; `N=16..512`: `0.472..0.513 / 0.943..0.992` | `0.471 / 0.942` (`69,636 cc`) vs Old `0.696 / 1.000` (`65,585 cc`) | Sustains `94.2%–100%` of `0.500 / 1.000` ceiling across `N=2..1024` |
| **AccumRetile (`accum_retile`, `AccumRows 8->16`)** | `20` | **`1.000` Store / `0.500..0.508` Read** vs Old `0.985..0.999` Store (`N=2..32`) | **`1.000 / 0.500` exact** (`32,853 cc`, `0` bubbles) | **10 / 10 points hit `100.0%` of `1.000 / 0.500` ceiling** |
| **RetileTranspose (`retile_transpose`, `Diagonal 16x16`)** | `20` | **`1.000 / 1.000` exact** vs Old `0.985..1.000` Store / **`0.941..0.955` Read** | **`1.000 / 1.000` exact (`32,853 cc`)** vs Old **`0.962 / 0.914` (`35,927 cc`)** | **`0`-cycle cut-through sustains `1.000 / 1.000` across all 10 / 10 points (`+9.4%` faster Read @ `N=1024`)** |

### 8.2 Cross-Boundary Micro-Architectural Refinements Validated by the 160-Point Full-Fabric Sweep
Running the 160-point `monolithic-n4-4x4` sweep uncovered and validated five clean cross-`(* synthesize *)` optimizations:
1. **`II = 1` Local-Lease Pipelining & Streaming `SmallPool` Warmup (`VirtualSpillClient` & `BSV_PMU`)**: Pipelining `LEASE_WAIT_LOCAL` at `1` page/cc (`can_alloc_mode_mask()` 0-arg bitmask + `nxt_leased >= 4` early readiness while background pre-allocation completes) and gating `step_lease_engine` on `bank_ready` eliminates all startup stalls and boot-time false spills, achieving exact **`1.000` Store** on `Bufferize` & `Scalar Accum` (`N = 2..8`, `limit 2` & `20`) and **`0.928..0.973` Store** on `Grouped Accum` (`+17.5%` over Old Monolith).
2. **`2,048`-Entry 4-Way Link-TLB with 0-Write-Port Bitvector Retirement (`VPDescriptorCore`)**: Scaling the Link-TLB to `4 x 512 = 2,048` pages (`16,384` tiles) and moving entry validity into `rg_way_valid[4]` bitvectors eliminates `way_rf` write-port contention on retirement (`Bufferize limit 20` Read `1.000` on `N = 4..512`) and eliminates Link-TLB overflow misses on spilled `Shuffle` (`N = 1024` Read **`0.987` vs Old `0.461` = `2.14x`**).
3. **Multi-Reply `RspSpace(Yes)` Lease Harvesting into `16`-Page `mode_ready_q` (`VirtualSpillClient`)**: Harvesting all valid `RspSpace(Yes)` donor replies per spanning-tree broadcast (instead of discarding replies `2..4`) multiplies cross-seam spill lease supply (`Shuffle` `N = 512` Store **`0.745` vs Old `0.515`**, `N = 1024` Store **`0.639` vs Old `0.481`**).
4. **Default `PMU_BFS_DEPTH = 6` On-Chip Spanning-Tree Radius (`Parameters.bsv` & `PMUSpillMeshRouter`)**: Because the Canonical XY Spanning-Tree has $O(1)$ per-PMU state and zero duplicate visits, raising `PMU_BFS_DEPTH` from `2` (`7` reachable PMUs = `7,168` tiles from `(2,1)`) to `6` (`30` reachable PMUs = `30,720` tiles) keeps `Repeat limit 20` (`N = 512, 1024`) and `Retile L2B/B2L` (`N = 128..1024`) completely in on-chip neighbor SRAM (`Repeat limit 20` **`2.31x–3.94x`** faster than Old Monolith; `Retile L2B/B2L` **`1.84x–1.86x`** faster).
5. **Remote RMW Ordering & Collision-Free `8,192`-Page Ordinal Link Table (`VirtualSpillClient`, `PhysicalTileBankServer`, `BSV_PMU`)**: `hasRemoteAccumHazard` orders remote reads behind in-flight remote RMWs, `rmw_local_q` decoupling sustains `II = 1.00` local SRAM accumulation (`0.9983` @ `N = 1024`), and `accum_seq_pg_rf` (`8,192` entries) eliminates multi-donor `PageHandle` hash collisions.
6. **Low-Cost `Drain-II` Roofline Optimization (`32`-Slot `CH_MODE` ROB + `8`-Walker Parallel Chained Footer Prefetcher + Non-SRAM Tail Un-Gating)**: Widening `CH_MODE` ROB from `16` to `32` slots (`48` total ROB entries inside the same single `RAM64` 6-LUT FPGA primitive depth, `0` extra BRAMs), un-gating `tail_cap_ok` on remote chunks, prioritizing `mode_ftr_req_q` ahead of tile reads on `mesh_req_data_q`, and running `8` parallel chained Link-TLB footer walkers (`canon_footer_walkers` over `probe_la_rf`, `0` new `RegFile`s) drops multi-hop `Drain-II` to **`1.000..1.026`** across `1..17` PMUs (`<= 16,384` tiles) and **`1.065..1.096`** all the way out to `41` PMUs (`41,984` tiles = `20.50 MiB` BF16, right on the physical `9/8 = 1.125` inbound NoC flit/tile roofline — **`4.06x` faster** than single-walker `4.447` and **`1.86x` faster than `Write-II`**).

<details>
<summary><b>Click to expand full 160 / 160 Point Self-Loop Sweep Table (<code>monolithic-n4-4x4</code>, <code>160/160 PASS</code>)</b></summary>

| Mode | Limit | N | Store tx | Store ceil | Read tx | Read ceil | Cycles | Status |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Bufferize | 2 | 2 | 1.000 | 1.000 | 0.985 | 1.000 | 149 | PASS |
| Bufferize | 2 | 4 | 1.000 | 1.000 | 1.000 | 1.000 | 213 | PASS |
| Bufferize | 2 | 8 | 1.000 | 1.000 | 1.000 | 1.000 | 341 | PASS |
| Bufferize | 2 | 16 | 0.972 | 1.000 | 0.972 | 1.000 | 612 | PASS |
| Bufferize | 2 | 32 | 0.986 | 1.000 | 0.986 | 1.000 | 1139 | PASS |
| Bufferize | 2 | 64 | 0.993 | 1.000 | 0.993 | 1.000 | 2195 | PASS |
| Bufferize | 2 | 128 | 0.996 | 1.000 | 0.996 | 1.000 | 4307 | PASS |
| Bufferize | 2 | 256 | 0.998 | 1.000 | 0.998 | 1.000 | 8531 | PASS |
| Bufferize | 2 | 512 | 0.999 | 1.000 | 0.999 | 1.000 | 16979 | PASS |
| Bufferize | 2 | 1024 | 0.968 | 1.000 | 0.966 | 1.000 | 35025 | PASS |
| Bufferize | 20 | 2 | 1.000 | 1.000 | 0.985 | 1.000 | 149 | PASS |
| Bufferize | 20 | 4 | 1.000 | 1.000 | 1.000 | 1.000 | 213 | PASS |
| Bufferize | 20 | 8 | 1.000 | 1.000 | 1.000 | 1.000 | 341 | PASS |
| Bufferize | 20 | 16 | 1.000 | 1.000 | 1.000 | 1.000 | 597 | PASS |
| Bufferize | 20 | 32 | 1.000 | 1.000 | 1.000 | 1.000 | 1124 | PASS |
| Bufferize | 20 | 64 | 1.000 | 1.000 | 1.000 | 1.000 | 2180 | PASS |
| Bufferize | 20 | 128 | 1.000 | 1.000 | 1.000 | 1.000 | 4292 | PASS |
| Bufferize | 20 | 256 | 1.000 | 1.000 | 1.000 | 1.000 | 8516 | PASS |
| Bufferize | 20 | 512 | 1.000 | 1.000 | 1.000 | 1.000 | 16964 | PASS |
| Bufferize | 20 | 1024 | 0.975 | 1.000 | 0.969 | 1.000 | 34910 | PASS |
| Scalar (chunk) accumulation | 2 | 2 | 1.000 | 1.000 | 0.508 | 0.500 | 149 | PASS |
| Scalar (chunk) accumulation | 2 | 4 | 1.000 | 1.000 | 0.256 | 0.250 | 213 | PASS |
| Scalar (chunk) accumulation | 2 | 8 | 1.000 | 1.000 | 0.129 | 0.125 | 341 | PASS |
| Scalar (chunk) accumulation | 2 | 16 | 0.903 | 1.000 | 0.057 | 0.062 | 650 | PASS |
| Scalar (chunk) accumulation | 2 | 32 | 0.949 | 1.000 | 0.030 | 0.031 | 1164 | PASS |
| Scalar (chunk) accumulation | 2 | 64 | 0.974 | 1.000 | 0.016 | 0.016 | 2188 | PASS |
| Scalar (chunk) accumulation | 2 | 128 | 0.987 | 1.000 | 0.008 | 0.008 | 4236 | PASS |
| Scalar (chunk) accumulation | 2 | 256 | 0.993 | 1.000 | 0.004 | 0.004 | 8332 | PASS |
| Scalar (chunk) accumulation | 2 | 512 | 0.997 | 1.000 | 0.002 | 0.002 | 16524 | PASS |
| Scalar (chunk) accumulation | 2 | 1024 | 0.998 | 1.000 | 0.001 | 0.001 | 32908 | PASS |
| Scalar (chunk) accumulation | 20 | 2 | 1.000 | 1.000 | 0.508 | 0.500 | 149 | PASS |
| Scalar (chunk) accumulation | 20 | 4 | 1.000 | 1.000 | 0.256 | 0.250 | 213 | PASS |
| Scalar (chunk) accumulation | 20 | 8 | 1.000 | 1.000 | 0.129 | 0.125 | 341 | PASS |
| Scalar (chunk) accumulation | 20 | 16 | 0.903 | 1.000 | 0.057 | 0.062 | 650 | PASS |
| Scalar (chunk) accumulation | 20 | 32 | 0.949 | 1.000 | 0.030 | 0.031 | 1164 | PASS |
| Scalar (chunk) accumulation | 20 | 64 | 0.974 | 1.000 | 0.016 | 0.016 | 2188 | PASS |
| Scalar (chunk) accumulation | 20 | 128 | 0.987 | 1.000 | 0.008 | 0.008 | 4236 | PASS |
| Scalar (chunk) accumulation | 20 | 256 | 0.993 | 1.000 | 0.004 | 0.004 | 8332 | PASS |
| Scalar (chunk) accumulation | 20 | 512 | 0.997 | 1.000 | 0.002 | 0.002 | 16524 | PASS |
| Scalar (chunk) accumulation | 20 | 1024 | 0.998 | 1.000 | 0.001 | 0.001 | 32908 | PASS |
| Grouped accumulation | 2 | 2 | 0.928 | 1.000 | 0.225 | 0.250 | 152 | PASS |
| Grouped accumulation | 2 | 4 | 0.948 | 1.000 | 0.248 | 0.250 | 218 | PASS |
| Grouped accumulation | 2 | 8 | 0.973 | 1.000 | 0.261 | 0.250 | 348 | PASS |
| Grouped accumulation | 2 | 16 | 0.985 | 1.000 | 0.268 | 0.250 | 609 | PASS |
| Grouped accumulation | 2 | 32 | 0.992 | 1.000 | 0.272 | 0.250 | 1137 | PASS |
| Grouped accumulation | 2 | 64 | 0.996 | 1.000 | 0.274 | 0.250 | 2193 | PASS |
| Grouped accumulation | 2 | 128 | 0.998 | 1.000 | 0.275 | 0.250 | 4305 | PASS |
| Grouped accumulation | 2 | 256 | 0.999 | 1.000 | 0.275 | 0.250 | 8529 | PASS |
| Grouped accumulation | 2 | 512 | 1.000 | 1.000 | 0.276 | 0.250 | 16977 | PASS |
| Grouped accumulation | 2 | 1024 | 0.976 | 1.000 | 0.268 | 0.250 | 34678 | PASS |
| Grouped accumulation | 20 | 2 | 0.928 | 1.000 | 0.225 | 0.250 | 152 | PASS |
| Grouped accumulation | 20 | 4 | 0.948 | 1.000 | 0.248 | 0.250 | 218 | PASS |
| Grouped accumulation | 20 | 8 | 0.973 | 1.000 | 0.261 | 0.250 | 348 | PASS |
| Grouped accumulation | 20 | 16 | 0.985 | 1.000 | 0.268 | 0.250 | 609 | PASS |
| Grouped accumulation | 20 | 32 | 0.992 | 1.000 | 0.272 | 0.250 | 1137 | PASS |
| Grouped accumulation | 20 | 64 | 0.996 | 1.000 | 0.274 | 0.250 | 2193 | PASS |
| Grouped accumulation | 20 | 128 | 0.998 | 1.000 | 0.275 | 0.250 | 4305 | PASS |
| Grouped accumulation | 20 | 256 | 0.999 | 1.000 | 0.275 | 0.250 | 8529 | PASS |
| Grouped accumulation | 20 | 512 | 1.000 | 1.000 | 0.276 | 0.250 | 16977 | PASS |
| Grouped accumulation | 20 | 1024 | 0.976 | 1.000 | 0.268 | 0.250 | 34678 | PASS |
| Repeat | 2 | 2 | 0.350 | 0.250 | 1.000 | 1.000 | 326 | PASS |
| Repeat | 2 | 4 | 0.319 | 0.250 | 1.000 | 1.000 | 584 | PASS |
| Repeat | 2 | 8 | 0.310 | 0.250 | 1.000 | 1.000 | 1100 | PASS |
| Repeat | 2 | 16 | 0.262 | 0.250 | 1.000 | 1.000 | 2132 | PASS |
| Repeat | 2 | 32 | 0.262 | 0.250 | 1.000 | 1.000 | 4196 | PASS |
| Repeat | 2 | 64 | 0.262 | 0.250 | 1.000 | 1.000 | 8324 | PASS |
| Repeat | 2 | 128 | 0.262 | 0.250 | 1.000 | 1.000 | 16580 | PASS |
| Repeat | 2 | 256 | 0.262 | 0.250 | 1.000 | 1.000 | 33092 | PASS |
| Repeat | 2 | 512 | 0.258 | 0.250 | 0.986 | 1.000 | 67076 | PASS |
| Repeat | 2 | 1024 | 0.257 | 0.250 | 0.981 | 1.000 | 134690 | PASS |
| Repeat | 20 | 2 | 0.621 | 0.250 | 1.000 | 1.000 | 326 | PASS |
| Repeat | 20 | 4 | 0.612 | 0.250 | 1.000 | 1.000 | 584 | PASS |
| Repeat | 20 | 8 | 0.626 | 0.250 | 1.000 | 1.000 | 1100 | PASS |
| Repeat | 20 | 16 | 0.639 | 0.250 | 1.000 | 1.000 | 2132 | PASS |
| Repeat | 20 | 32 | 0.640 | 0.250 | 1.000 | 1.000 | 4196 | PASS |
| Repeat | 20 | 64 | 0.640 | 0.250 | 0.976 | 1.000 | 8527 | PASS |
| Repeat | 20 | 128 | 0.626 | 0.250 | 0.959 | 1.000 | 17281 | PASS |
| Repeat | 20 | 256 | 0.622 | 0.250 | 0.958 | 1.000 | 34532 | PASS |
| Repeat | 20 | 512 | 0.622 | 0.250 | 0.970 | 1.000 | 68116 | PASS |
| Repeat | 20 | 1024 | 0.478 | 0.250 | 0.956 | 1.000 | 138226 | PASS |
| Passthrough | 2 | 2 | 1.000 | 1.000 | 1.000 | 1.000 | 149 | PASS |
| Passthrough | 2 | 4 | 1.000 | 1.000 | 1.000 | 1.000 | 213 | PASS |
| Passthrough | 2 | 8 | 1.000 | 1.000 | 1.000 | 1.000 | 341 | PASS |
| Passthrough | 2 | 16 | 1.000 | 1.000 | 1.000 | 1.000 | 597 | PASS |
| Passthrough | 2 | 32 | 1.000 | 1.000 | 1.000 | 1.000 | 1109 | PASS |
| Passthrough | 2 | 64 | 1.000 | 1.000 | 1.000 | 1.000 | 2133 | PASS |
| Passthrough | 2 | 128 | 1.000 | 1.000 | 1.000 | 1.000 | 4181 | PASS |
| Passthrough | 2 | 256 | 1.000 | 1.000 | 1.000 | 1.000 | 8277 | PASS |
| Passthrough | 2 | 512 | 1.000 | 1.000 | 1.000 | 1.000 | 16469 | PASS |
| Passthrough | 2 | 1024 | 1.000 | 1.000 | 1.000 | 1.000 | 32853 | PASS |
| Passthrough | 20 | 2 | 1.000 | 1.000 | 1.000 | 1.000 | 149 | PASS |
| Passthrough | 20 | 4 | 1.000 | 1.000 | 1.000 | 1.000 | 213 | PASS |
| Passthrough | 20 | 8 | 1.000 | 1.000 | 1.000 | 1.000 | 341 | PASS |
| Passthrough | 20 | 16 | 1.000 | 1.000 | 1.000 | 1.000 | 597 | PASS |
| Passthrough | 20 | 32 | 1.000 | 1.000 | 1.000 | 1.000 | 1109 | PASS |
| Passthrough | 20 | 64 | 1.000 | 1.000 | 1.000 | 1.000 | 2133 | PASS |
| Passthrough | 20 | 128 | 1.000 | 1.000 | 1.000 | 1.000 | 4181 | PASS |
| Passthrough | 20 | 256 | 1.000 | 1.000 | 1.000 | 1.000 | 8277 | PASS |
| Passthrough | 20 | 512 | 1.000 | 1.000 | 1.000 | 1.000 | 16469 | PASS |
| Passthrough | 20 | 1024 | 1.000 | 1.000 | 1.000 | 1.000 | 32853 | PASS |
| Retile linear-to-blocked | 20 | 2 | 0.667 | 1.000 | 0.481 | 1.000 | 234 | PASS |
| Retile linear-to-blocked | 20 | 4 | 0.790 | 1.000 | 0.650 | 1.000 | 330 | PASS |
| Retile linear-to-blocked | 20 | 8 | 0.883 | 1.000 | 0.788 | 1.000 | 522 | PASS |
| Retile linear-to-blocked | 20 | 16 | 0.938 | 1.000 | 0.881 | 1.000 | 906 | PASS |
| Retile linear-to-blocked | 20 | 32 | 0.968 | 1.000 | 0.937 | 1.000 | 1674 | PASS |
| Retile linear-to-blocked | 20 | 64 | 0.984 | 1.000 | 0.946 | 1.000 | 3257 | PASS |
| Retile linear-to-blocked | 20 | 128 | 0.944 | 1.000 | 0.942 | 1.000 | 6580 | PASS |
| Retile linear-to-blocked | 20 | 256 | 0.871 | 1.000 | 0.916 | 1.000 | 13813 | PASS |
| Retile linear-to-blocked | 20 | 512 | 0.892 | 1.000 | 0.905 | 1.000 | 22976 | PASS |
| Retile linear-to-blocked | 20 | 1024 | 0.903 | 1.000 | 0.913 | 1.000 | 40790 | PASS |
| Retile blocked-to-linear | 20 | 2 | 0.667 | 1.000 | 0.339 | 1.000 | 290 | PASS |
| Retile blocked-to-linear | 20 | 4 | 0.800 | 1.000 | 0.506 | 1.000 | 386 | PASS |
| Retile blocked-to-linear | 20 | 8 | 0.889 | 1.000 | 0.672 | 1.000 | 578 | PASS |
| Retile blocked-to-linear | 20 | 16 | 0.941 | 1.000 | 0.804 | 1.000 | 962 | PASS |
| Retile blocked-to-linear | 20 | 32 | 0.970 | 1.000 | 0.891 | 1.000 | 1730 | PASS |
| Retile blocked-to-linear | 20 | 64 | 0.985 | 1.000 | 0.910 | 1.000 | 3343 | PASS |
| Retile blocked-to-linear | 20 | 128 | 0.936 | 1.000 | 0.882 | 1.000 | 6885 | PASS |
| Retile blocked-to-linear | 20 | 256 | 0.869 | 1.000 | 0.906 | 1.000 | 13917 | PASS |
| Retile blocked-to-linear | 20 | 512 | 0.893 | 1.000 | 0.906 | 1.000 | 22962 | PASS |
| Retile blocked-to-linear | 20 | 1024 | 0.899 | 1.000 | 0.907 | 1.000 | 41009 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 2 | 0.533 | 0.800 | 0.333 | 1.000 | 235 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 4 | 0.593 | 0.800 | 0.500 | 1.000 | 255 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 8 | 0.681 | 0.800 | 0.667 | 1.000 | 295 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 16 | 0.736 | 0.800 | 0.800 | 1.000 | 375 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 32 | 0.766 | 0.800 | 0.889 | 1.000 | 535 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 64 | 0.783 | 0.800 | 0.941 | 1.000 | 855 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 128 | 0.791 | 0.800 | 0.970 | 1.000 | 1495 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 256 | 0.780 | 0.800 | 0.974 | 1.000 | 2815 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 512 | 0.745 | 0.800 | 0.979 | 1.000 | 5554 | PASS |
| Shuffle (multi-bucket MoE) | 20 | 1024 | 0.639 | 0.800 | 0.987 | 1.000 | 11789 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 2 | 1.000 | 0.500 | 1.000 | 1.000 | 188 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 4 | 0.703 | 0.500 | 1.000 | 1.000 | 316 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 8 | 0.564 | 0.500 | 1.000 | 1.000 | 572 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 16 | 0.513 | 0.500 | 0.992 | 1.000 | 1092 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 32 | 0.491 | 0.500 | 0.966 | 1.000 | 2180 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 64 | 0.481 | 0.500 | 0.953 | 1.000 | 4356 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 128 | 0.476 | 0.500 | 0.947 | 1.000 | 8708 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 256 | 0.473 | 0.500 | 0.944 | 1.000 | 17412 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 512 | 0.472 | 0.500 | 0.943 | 1.000 | 34820 | PASS |
| RetileStreamify (SplitRows 16->8) | 20 | 1024 | 0.471 | 0.500 | 0.942 | 1.000 | 69636 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 2 | 1.000 | 1.000 | 0.508 | 0.500 | 149 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 4 | 1.000 | 1.000 | 0.504 | 0.500 | 213 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 8 | 1.000 | 1.000 | 0.502 | 0.500 | 341 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 16 | 1.000 | 1.000 | 0.501 | 0.500 | 597 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 32 | 1.000 | 1.000 | 0.500 | 0.500 | 1109 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 64 | 1.000 | 1.000 | 0.500 | 0.500 | 2133 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 128 | 1.000 | 1.000 | 0.500 | 0.500 | 4181 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 256 | 1.000 | 1.000 | 0.500 | 0.500 | 8277 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 512 | 1.000 | 1.000 | 0.500 | 0.500 | 16469 | PASS |
| AccumRetile (AccumRows 8->16) | 20 | 1024 | 1.000 | 1.000 | 0.500 | 0.500 | 32853 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 2 | 1.000 | 1.000 | 1.000 | 1.000 | 149 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 4 | 1.000 | 1.000 | 1.000 | 1.000 | 213 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 8 | 1.000 | 1.000 | 1.000 | 1.000 | 341 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 16 | 1.000 | 1.000 | 1.000 | 1.000 | 597 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 32 | 1.000 | 1.000 | 1.000 | 1.000 | 1109 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 64 | 1.000 | 1.000 | 1.000 | 1.000 | 2133 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 128 | 1.000 | 1.000 | 1.000 | 1.000 | 4181 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 256 | 1.000 | 1.000 | 1.000 | 1.000 | 8277 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 512 | 1.000 | 1.000 | 1.000 | 1.000 | 16469 | PASS |
| RetileTranspose (Diagonal Reblock 16x16) | 20 | 1024 | 1.000 | 1.000 | 1.000 | 1.000 | 32853 | PASS |

</details>
