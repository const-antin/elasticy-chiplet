package L2Cache;

import Vector::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import ClientServer::*;
import BRAMCore::*;
import RegFile::*;
import Connectable::*;

import CacheTypes::*;
import Parameters::*;
import Types::*;
import PMUTypes::*;

import Semi_FIFOF::*;
import AXI4_Types::*;
import ConfigReg::*;

// ================================================================
// L2 Cache — write-back, multi-port, round-robin arbitrated
//
// Parameters:
//   l2LineSize — tiles per L2 cache line (e.g. 8)
//   l1LineSize — tiles per L1 cache line (for request format)
//   numSets    — number of sets (any positive integer)
//   numWays    — associativity
//   numPorts   — number of upstream L1 ports (parameterizable)
//
// Dual AXI4 master ports for off-chip:
//   Data bus (tile-width) + Meta bus (32-bit), bursting in lockstep.
//
// Ensure pageSize >= l2LineSize in the off-chip memory so that
// bursts do not cross page boundaries.
//
// Tag/LRU arrays use RegFile for scalable O(1) access.
// Pipelining is NOT used in hit rules — the tag lookup happens
// only in doArbitrateAndTagCheck, keeping RegFile port usage low.
// ================================================================

typedef struct {
    Bool              valid;
    Bool              dirty;
    Bit#(tagBits)     tag;
} L2TagEntry#(numeric type tagBits) deriving (Bits, Eq, FShow);

typedef enum {
    L2_IDLE,
    L2_HIT_RESPOND,     // BRAM data ready for read hit
    L2_HIT_WRITE_MERGE, // BRAM data ready for write hit RMW
    L2_EVICT_BRAM,      // BRAM data ready for dirty victim
    L2_EVICT_AXI_ADDR,  // send AXI write address for eviction
    L2_EVICT_AXI_DATA,  // burst-write dirty line over AXI
    L2_EVICT_AXI_RESP,  // wait for AXI write response
    L2_FILL_AXI_ADDR,   // send AXI read address for fill
    L2_FILL_AXI_DATA,   // burst-read from AXI
    L2_FILL_WRITE       // write filled line into BRAM
} L2State deriving (Bits, Eq, FShow);

typedef enum {
    BP_IDLE,
    BP_SEND_AXI_READ,
    BP_SEND_AXI_WRITE,
    BP_READ_DATA,
    BP_WRITE_DATA,
    BP_WRITE_RESP
} L2BypassState deriving (Bits, Eq, FShow);

// Keep dynamic zero-counter statistics safe before display guards are evaluated.
(* noinline *)
function UInt#(32) l2StatsDenominator(UInt#(32) count);
    return count == 0 ? 1 : count;
endfunction

// ----------------------------------------------------------------
// Interface
// ----------------------------------------------------------------

interface L2Cache#(numeric type l2LineSize,
                   numeric type l1LineSize,
                   numeric type numSets,
                   numeric type numWays,
                   numeric type numPorts);

    interface Vector#(numPorts, Server#(CacheLineReq#(l1LineSize),
                                        CacheLineResp#(l1LineSize))) fromL1;
    interface AXI4_M_IFC#(AXI_Id_Width, AXI_Addr_Width,
                           AXI_Data_Width, AXI_User_Width) toOffChip_Data;
    interface AXI4_M_IFC#(AXI_Id_Width, AXI_Addr_Width,
                           AXI_Meta_Width, AXI_User_Width) toOffChip_Meta;

    method Action displayStats();

    (* always_ready *)
    method Bool offchip_read_credit_wanted();
    (* always_ready *)
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);

    (* always_ready *)
    method Bit#(4) dbg_l2_state();
    (* always_ready *)
    method Bit#(TAdd#(numPorts,numPorts)) dbg_portQ_status();
endinterface

// ----------------------------------------------------------------
// Module
// ----------------------------------------------------------------

module mkL2Cache (L2Cache#(l2LineSize, l1LineSize, numSets, numWays, numPorts))
    provisos (
        Log#(l2LineSize, l2OffBits),
        Add#(l2OffBits, l2TagBits, VAddrWidth),

        Mul#(l2LineSize, SizeOf#(CacheTile), l2LineBits),
        Bits#(Vector#(l2LineSize, CacheTile), l2LineBits),
        Bits#(L2TagEntry#(l2TagBits), l2TagEntryBits),

        Add#(1, _a, numWays),
        Add#(1, _b, l2LineSize),
        Add#(1, _c, numPorts),
        Add#(1, _d, l1LineSize),
        Log#(numWays, wayIdxBits),
        Log#(l1LineSize, l1OffBits),

        Add#(l2OffBits, 0, TLog#(l2LineSize)),
        Add#(l1OffBits, 0, TLog#(l1LineSize)),

        Add#(AXI_Data_Width, 0, SizeOf#(Tile)),

        // truncate provisos
        Add#(l2OffBits, _e, VAddrWidth),
        Add#(TLog#(numSets), _g, l2TagBits),

        // l1LineSize fits in l2LineSize
        Add#(l1LineSize, _f, l2LineSize)
    );

    Integer iNumSets  = valueOf(numSets);
    Integer iNumWays  = valueOf(numWays);
    Integer iNumPorts = valueOf(numPorts);
    Integer iL2Line   = valueOf(l2LineSize);
    Integer iL1Line   = valueOf(l1LineSize);

    // ============================================================
    // Storage — RegFile-based for scalable O(1) access
    // ============================================================

    Vector#(numWays, BRAM_DUAL_PORT#(Bit#(TLog#(numSets)), Vector#(l2LineSize, CacheTile)))
        dataBrams <- replicateM(mkBRAMCore2(iNumSets, False));

    Vector#(numWays, RegFile#(Bit#(TLog#(numSets)), L2TagEntry#(l2TagBits))) tagArray
        <- replicateM(mkRegFileFull);

    Vector#(numWays, RegFile#(Bit#(TLog#(numSets)), UInt#(TLog#(numWays)))) lruCounters
        <- replicateM(mkRegFileFull);

    Vector#(numWays, RegFile#(Bit#(TLog#(numSets)), Bool)) wasReadSinceInstall
        <- replicateM(mkRegFileFull);

    // One dead bit per tile, but only l1LineSize wide, so it describes exactly
    // one L1 subline. doHitRespond marks the whole L2 line clean once this mask
    // is fully dead, which is only sound while an L2 line *is* a single L1
    // subline. With a wider L2 line the mask would have to be l2LineSize wide,
    // otherwise one dead subline would drop the other sublines' dirty data.
    if (valueOf(l2LineSize) != valueOf(l1LineSize))
        errorM("L2Cache: deadTiles is l1LineSize wide, so L2_LINE_SIZE must equal L1_LINE_SIZE. Widen deadTiles to l2LineSize before decoupling them, otherwise one fully-dead L1 subline marks the whole L2 line clean and discards the other sublines' dirty data.");

    Vector#(numWays, RegFile#(Bit#(TLog#(numSets)), Bit#(l1LineSize))) deadTiles
        <- replicateM(mkRegFileFull);

    Reg#(Bool) l2_initialized <- mkReg(False);
    Reg#(Bit#(TLog#(numSets))) l2_initIdx <- mkReg(0);

    // ============================================================
    // Per-port FIFOs
    // ============================================================

    Vector#(numPorts, FIFOF#(CacheLineReq#(l1LineSize)))  portReqQs  <- replicateM(mkFIFOF);
    Vector#(numPorts, FIFOF#(CacheLineResp#(l1LineSize))) portRespQs <- replicateM(mkFIFOF);

    // ============================================================
    // Round-robin pointer
    // ============================================================

    Reg#(UInt#(TLog#(numPorts))) rrPtr <- mkReg(0);

    // ============================================================
    // AXI4 buffers
    // ============================================================

    AXI4_Buffer_IFC#(AXI_Id_Width, AXI_Addr_Width, AXI_Data_Width, AXI_User_Width)
        axiDataBuf <- mkAXI4_Buffer;
    AXI4_Buffer_IFC#(AXI_Id_Width, AXI_Addr_Width, AXI_Meta_Width, AXI_User_Width)
        axiMetaBuf <- mkAXI4_Buffer;

    // ============================================================
    // State
    // ============================================================

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    Reg#(L2State)                                 state       <- mkReg(L2_IDLE);
    Reg#(UInt#(TLog#(numPorts)))                  grantedPort <- mkReg(0);
    Reg#(CacheLineReq#(l1LineSize))               activeReq   <- mkRegU;
    Reg#(UInt#(TLog#(numWays)))                   activeWay   <- mkReg(0);
    Reg#(UInt#(TAdd#(TLog#(l2LineSize), 1)))      burstIdx    <- mkReg(0);
    Reg#(Vector#(l2LineSize, CacheTile))          lineBuf     <- mkRegU;

    // Saved state from doArbitrateAndTagCheck — avoids extra RegFile reads
    Reg#(Bit#(l2TagBits)) savedVictimTagBits <- mkRegU;
    Reg#(Bool)            savedHitDirty      <- mkReg(False);
    Reg#(Bool)            savedVictimWasValid <- mkReg(False);

    // Performance counters
    Reg#(UInt#(32)) ctr_read_hits     <- mkReg(0);
    Reg#(UInt#(32)) ctr_read_misses   <- mkReg(0);
    Reg#(UInt#(32)) ctr_write_hits    <- mkReg(0);
    Reg#(UInt#(32)) ctr_write_misses  <- mkReg(0);
    Reg#(UInt#(32)) ctr_evictions     <- mkReg(0);
    Reg#(UInt#(32)) ctr_total_cycles  <- mkReg(0);
    Reg#(UInt#(32)) ctr_busy_cycles   <- mkReg(0);
    Reg#(UInt#(32)) ctr_peak_valid_lines   <- mkReg(0);
    Reg#(UInt#(32)) ctr_conflict_evictions <- mkReg(0);
    Reg#(UInt#(32)) ctr_clean_evictions    <- mkReg(0);
    Reg#(UInt#(32)) ctr_cold_read_misses   <- mkReg(0);
    Reg#(UInt#(32)) ctr_cold_write_misses  <- mkReg(0);
    Reg#(UInt#(32)) ctr_useful_evictions   <- mkReg(0);
    Reg#(UInt#(32)) ctr_dead_evictions     <- mkReg(0);
    Reg#(UInt#(32)) ctr_lines_cleaned_by_hint <- mkReg(0);
    Vector#(numPorts, Reg#(UInt#(32))) ctr_port_reqs <- replicateM(mkReg(0));

    // Running counters (replace iterative countValidLines/countDirtyLines)
    Reg#(UInt#(32)) ctr_cur_valid_lines <- mkReg(0);
    Reg#(UInt#(32)) ctr_cur_dirty_lines <- mkReg(0);

    // ============================================================
    // Helpers
    // ============================================================

    function Bit#(l2TagBits) l2Tag(VirtualAddr a);
        Bit#(VAddrWidth) raw = pack(a);
        return raw[valueOf(VAddrWidth)-1 : valueOf(l2OffBits)];
    endfunction

    function Bit#(TLog#(numSets)) l2SetIdx(VirtualAddr a);
        Bit#(VAddrWidth) raw = pack(a);
        Bit#(l2TagBits) upper = raw[valueOf(VAddrWidth)-1 : valueOf(l2OffBits)];
        Bit#(l2TagBits) hash = truncate(raw >> 34);
        Bit#(l2TagBits) hashed = upper ^ hash;
        return truncate(hashed % fromInteger(iNumSets));
    endfunction

    function Bit#(l2OffBits) l2Offset(VirtualAddr a);
        return truncate(pack(a));
    endfunction

    function VirtualAddr l2RebuildAddr(Bit#(l2TagBits) t);
        Bit#(l2OffBits) z = 0;
        return unpack({t, z});
    endfunction

    function Bit#(AXI_Addr_Width) toAxiAddr(VirtualAddr a);
        Bit#(VAddrWidth) raw = pack(a);
        return zeroExtend(raw) << valueOf(TLog#(TDiv#(SizeOf#(Tile), 8)));
    endfunction

    function Action l2TouchLRU(Bit#(TLog#(numSets)) si, UInt#(TLog#(numWays)) way);
        action
            let oldRank = lruCounters[pack(way)].sub(si);
            for (Integer w = 0; w < iNumWays; w = w + 1) begin
                let rank = lruCounters[w].sub(si);
                lruCounters[w].upd(si, (fromInteger(w) == way) ? 0
                                      : (rank < oldRank ? rank + 1 : rank));
            end
        endaction
    endfunction

    function UInt#(TLog#(l2LineSize)) l1SubStart(VirtualAddr a);
        Bit#(l2OffBits) off = l2Offset(a);
        Bit#(l2OffBits) mask = ~((1 << valueOf(l1OffBits)) - 1);
        return unpack(off & mask);
    endfunction

    function AXI4_Size tileAxiSize();
        return fv_num_bytes_to_AXI4_Size(fromInteger(valueOf(TDiv#(SizeOf#(Tile), 8))));
    endfunction

    // ============================================================
    // Initialization — one set per cycle
    // ============================================================

    Bit#(l1LineSize) dtL2Zero = 0;
    Bit#(l1LineSize) dtL2AllDead = ~dtL2Zero;

    rule l2Init if (!l2_initialized);
        for (Integer w = 0; w < iNumWays; w = w + 1) begin
            tagArray[w].upd(l2_initIdx, L2TagEntry { valid: False, dirty: False, tag: 0 });
            lruCounters[w].upd(l2_initIdx, fromInteger(w));
            wasReadSinceInstall[w].upd(l2_initIdx, False);
            deadTiles[w].upd(l2_initIdx, dtL2AllDead);
        end
        if (l2_initIdx == fromInteger(iNumSets - 1))
            l2_initialized <= True;
        l2_initIdx <= l2_initIdx + 1;
    endrule

    // ============================================================
    // Cycle counting
    // ============================================================

    (* no_implicit_conditions, fire_when_enabled *)
    rule l2CountCycles;
        ctr_total_cycles <= ctr_total_cycles + 1;
        if (state != L2_IDLE) ctr_busy_cycles <= ctr_busy_cycles + 1;
    endrule

    // ============================================================
    // Rules
    // ============================================================

    // ---- Arbitrate + tag check ----
    // Two-phase approach to keep RegFile port usage low:
    //   Phase 1: Round-robin port selection (no tag access).
    //   Phase 2: Single combined tag/LRU lookup for the selected port.
    rule doArbitrateAndTagCheck (state == L2_IDLE && l2_initialized);
        // Phase 1: round-robin port selection
        Maybe#(UInt#(TLog#(numPorts))) selPort = tagged Invalid;
        CacheLineReq#(l1LineSize) selReq = ?;
        for (Integer i = 0; i < iNumPorts; i = i + 1) begin
            if (!isValid(selPort)) begin
                UInt#(TAdd#(TLog#(numPorts), 1)) wide = zeroExtend(rrPtr) + fromInteger(i);
                if (wide >= fromInteger(iNumPorts)) wide = wide - fromInteger(iNumPorts);
                UInt#(TLog#(numPorts)) idx = truncate(wide);
                if (portReqQs[idx].notEmpty) begin
                    selPort = tagged Valid idx;
                    selReq = portReqQs[idx].first;
                end
            end
        end

        // Phase 2: tag lookup (only for selected port)
        if (selPort matches tagged Valid .idx) begin
            portReqQs[idx].deq;
            grantedPort <= idx;
            activeReq   <= selReq;
            UInt#(TAdd#(TLog#(numPorts), 1)) nxt = zeroExtend(idx) + 1;
            rrPtr <= (nxt >= fromInteger(iNumPorts)) ? 0 : truncate(nxt);
            ctr_port_reqs[idx] <= ctr_port_reqs[idx] + 1;

            let si = l2SetIdx(selReq.addr);
            let t  = l2Tag(selReq.addr);

            Maybe#(UInt#(TLog#(numWays))) hitWay = tagged Invalid;
            Bool hitDirty = False;
            UInt#(TLog#(numWays)) victim = 0;
            Bool gotInv = False;
            UInt#(TLog#(numWays)) maxL = 0;
            Bit#(l2TagBits) victimTagBits = 0;
            Bool victimValid = False;
            Bool victimDirty = False;

            for (Integer w = 0; w < iNumWays; w = w + 1) begin
                let te = tagArray[w].sub(si);
                let lc = lruCounters[w].sub(si);

                if (te.valid && te.tag == t) begin
                    hitWay = tagged Valid fromInteger(w);
                    hitDirty = te.dirty;
                end

                if (!gotInv && !te.valid) begin
                    victim = fromInteger(w); gotInv = True;
                    victimTagBits = te.tag;
                    victimValid = False;
                    victimDirty = False;
                end else if (!gotInv && lc >= maxL) begin
                    maxL = lc; victim = fromInteger(w);
                    victimTagBits = te.tag;
                    victimValid = te.valid;
                    victimDirty = te.dirty;
                end
            end

            if (hitWay matches tagged Valid .w) begin
                dataBrams[w].a.put(False, si, ?);
                activeWay <= w;
                l2TouchLRU(si, w);
                savedHitDirty <= hitDirty;
                state <= (selReq.reqType == CacheReq_Read) ? L2_HIT_RESPOND
                                                            : L2_HIT_WRITE_MERGE;
                if (selReq.reqType == CacheReq_Read) begin
                    ctr_read_hits <= ctr_read_hits + 1;
                    wasReadSinceInstall[pack(w)].upd(si, True);
                end else
                    ctr_write_hits <= ctr_write_hits + 1;
            end else begin
                activeWay <= victim;
                savedVictimTagBits  <= victimTagBits;
                savedVictimWasValid <= victimValid;
                if (selReq.reqType == CacheReq_Read) begin
                    ctr_read_misses <= ctr_read_misses + 1;
                    if (!victimValid) ctr_cold_read_misses <= ctr_cold_read_misses + 1;
                end else begin
                    ctr_write_misses <= ctr_write_misses + 1;
                    if (!victimValid) ctr_cold_write_misses <= ctr_cold_write_misses + 1;
                end
                if (victimValid && victimDirty) begin
                    dataBrams[victim].a.put(False, si, ?);
                    state <= L2_EVICT_BRAM;
                end else
                    state <= L2_FILL_AXI_ADDR;
            end
        end
    endrule

    // ---- Hit: respond to read (no pipelining — returns to IDLE) ----
    rule doHitRespond (state == L2_HIT_RESPOND);
        let l2Line = dataBrams[activeWay].a.read();
        let start  = l1SubStart(activeReq.addr);

        Vector#(l1LineSize, CacheTile) sub = ?;
        for (Integer i = 0; i < iL1Line; i = i + 1)
            sub[i] = l2Line[start + fromInteger(i)];

`ifndef CACHE_NO_DEALLOC
        // The L2's only dealloc effect: a read carrying dead tiles accumulates
        // them, and once the whole tracked mask is dead the line is marked clean
        // so it is never written back to DRAM. CACHE_NO_DEALLOC disables it,
        // leaving a plain writeback L2.
        if (activeReq.deadMask != 0 && savedHitDirty) begin
            let si = l2SetIdx(activeReq.addr);
            Bit#(l1LineSize) curDead = deadTiles[pack(activeWay)].sub(si);
            curDead = curDead | activeReq.deadMask;
            deadTiles[pack(activeWay)].upd(si, curDead);

            if (curDead == dtL2AllDead) begin
                tagArray[pack(activeWay)].upd(si, L2TagEntry {
                    valid: True, dirty: False, tag: l2Tag(activeReq.addr)
                });
                ctr_cur_dirty_lines <= ctr_cur_dirty_lines - 1;
                ctr_lines_cleaned_by_hint <= ctr_lines_cleaned_by_hint + 1;
            end
        end
`endif

        portRespQs[grantedPort].enq(CacheLineResp { data: sub, txn: activeReq.txn });
        state <= L2_IDLE;
    endrule

    // ---- Hit: write merge (RMW, no pipelining — returns to IDLE) ----
    rule doHitWriteMerge (state == L2_HIT_WRITE_MERGE);
        let si     = l2SetIdx(activeReq.addr);
        let l2Line = dataBrams[activeWay].a.read();
        let start  = l1SubStart(activeReq.addr);

        Vector#(l2LineSize, CacheTile) merged = l2Line;
        for (Integer i = 0; i < iL1Line; i = i + 1)
            if (activeReq.writeMask[i] == 1)
                merged[start + fromInteger(i)] = activeReq.data[i];

        dataBrams[activeWay].b.put(True, si, merged);

        let oldDead = deadTiles[pack(activeWay)].sub(si);
        deadTiles[pack(activeWay)].upd(si, (oldDead & ~activeReq.writeMask)
                                         | (activeReq.deadMask & activeReq.writeMask));

        if (!savedHitDirty) ctr_cur_dirty_lines <= ctr_cur_dirty_lines + 1;
        tagArray[pack(activeWay)].upd(si, L2TagEntry {
            valid: True, dirty: True, tag: l2Tag(activeReq.addr)
        });

        portRespQs[grantedPort].enq(CacheLineResp { data: replicate(defaultCacheTile()), txn: activeReq.txn });
        state <= L2_IDLE;
    endrule

    // ---- Eviction: BRAM data ready ----
    rule doEvictBram (state == L2_EVICT_BRAM);
        lineBuf <= dataBrams[activeWay].a.read();
        ctr_evictions <= ctr_evictions + 1;
        if (ctr_cur_valid_lines < fromInteger(iNumSets * iNumWays))
            ctr_conflict_evictions <= ctr_conflict_evictions + 1;
        let si = l2SetIdx(activeReq.addr);
        if (wasReadSinceInstall[pack(activeWay)].sub(si))
            ctr_useful_evictions <= ctr_useful_evictions + 1;
        else
            ctr_dead_evictions <= ctr_dead_evictions + 1;
        state   <= L2_EVICT_AXI_ADDR;
    endrule

    // ---- Eviction: send AXI write address (credit-gated) ----
    rule doEvictAxiAddr (state == L2_EVICT_AXI_ADDR);
        let evAddr = toAxiAddr(l2RebuildAddr(savedVictimTagBits));

        axiDataBuf.ifc_S.i_AW.enq(AXI4_AW {
            awid: 0, awaddr: evAddr,
            awlen: fromInteger(iL2Line - 1),
            awsize: tileAxiSize(),
            awburst: axburst_incr,
            awlock: axlock_normal,
            awcache: awcache_norm_noncache_nonbuf,
            awprot: 0, awqos: 0, awregion: 0, awuser: 0
        });
        axiMetaBuf.ifc_S.i_AW.enq(AXI4_AW {
            awid: 0, awaddr: evAddr,
            awlen: fromInteger(iL2Line - 1),
            awsize: axsize_4,
            awburst: axburst_incr,
            awlock: axlock_normal,
            awcache: awcache_norm_noncache_nonbuf,
            awprot: 0, awqos: 0, awregion: 0, awuser: 0
        });

        burstIdx <= 0;
        state <= L2_EVICT_AXI_DATA;
    endrule

    // ---- Eviction: burst-write data beats ----
    rule doEvictAxiData (state == L2_EVICT_AXI_DATA && oc_wr_grant_w);
        let ct = lineBuf[burstIdx];
        Bool last = (burstIdx == fromInteger(iL2Line - 1));

        axiDataBuf.ifc_S.i_W.enq(AXI4_W {
            wdata: pack(ct.t), wstrb: ~0, wlast: last, wuser: 0
        });
        axiMetaBuf.ifc_S.i_W.enq(AXI4_W {
            wdata: packTileMeta(ct.st, ct.t_st, ct.et), wstrb: ~0, wlast: last, wuser: 0
        });

        if (last) begin
            state <= L2_EVICT_AXI_RESP;
        end else
            burstIdx <= burstIdx + 1;
    endrule

    // ---- Eviction: wait for B responses, then fill ----
    rule doEvictAxiResp (state == L2_EVICT_AXI_RESP
                         && axiDataBuf.ifc_S.o_B.notEmpty
                         && axiMetaBuf.ifc_S.o_B.notEmpty);
        axiDataBuf.ifc_S.o_B.deq;
        axiMetaBuf.ifc_S.o_B.deq;

        let si = l2SetIdx(activeReq.addr);
        tagArray[pack(activeWay)].upd(si, L2TagEntry { valid: False, dirty: False, tag: 0 });
        deadTiles[pack(activeWay)].upd(si, dtL2AllDead);
        ctr_cur_valid_lines <= ctr_cur_valid_lines - 1;
        ctr_cur_dirty_lines <= ctr_cur_dirty_lines - 1;
        savedVictimWasValid <= False;

        state <= L2_FILL_AXI_ADDR;
    endrule

    // ---- Fill: send AXI read address (credit-gated) ----
    // A full-line write supplies every byte: do not fetch data it replaces.
    rule installFullWrite (state == L2_FILL_AXI_ADDR
                           && activeReq.reqType == CacheReq_Write && activeReq.writeMask == ~0);
        lineBuf <= replicate(defaultCacheTile());
        state <= L2_FILL_WRITE;
    endrule

    rule doFillAxiAddr (state == L2_FILL_AXI_ADDR && oc_rd_grant_w
                        && !(activeReq.reqType == CacheReq_Write && activeReq.writeMask == ~0));
        let si = l2SetIdx(activeReq.addr);
        let t  = l2Tag(activeReq.addr);
        let fillAddr = toAxiAddr(l2RebuildAddr(t));

        axiDataBuf.ifc_S.i_AR.enq(AXI4_AR {
            arid: 0, araddr: fillAddr,
            arlen: fromInteger(iL2Line - 1),
            arsize: tileAxiSize(),
            arburst: axburst_incr,
            arlock: axlock_normal,
            arcache: arcache_norm_noncache_nonbuf,
            arprot: 0, arqos: 0, arregion: 0, aruser: 0
        });
        axiMetaBuf.ifc_S.i_AR.enq(AXI4_AR {
            arid: 0, araddr: fillAddr,
            arlen: fromInteger(iL2Line - 1),
            arsize: axsize_4,
            arburst: axburst_incr,
            arlock: axlock_normal,
            arcache: arcache_norm_noncache_nonbuf,
            arprot: 0, arqos: 0, arregion: 0, aruser: 0
        });

        burstIdx <= 0;
        lineBuf  <= replicate(defaultCacheTile());
        state    <= L2_FILL_AXI_DATA;
    endrule

    // ---- Fill: receive burst read data ----
    rule doFillAxiData (state == L2_FILL_AXI_DATA
                        && axiDataBuf.ifc_S.o_R.notEmpty
                        && axiMetaBuf.ifc_S.o_R.notEmpty);
        let rD = axiDataBuf.ifc_S.o_R.first; axiDataBuf.ifc_S.o_R.deq;
        let rM = axiMetaBuf.ifc_S.o_R.first; axiMetaBuf.ifc_S.o_R.deq;

        let {st, t_st, et} = unpackTileMeta(rM.rdata);
        let ct = CacheTile { t: unpack(rD.rdata), st: st, t_st: t_st, et: et };

        let tmpLine = lineBuf;
        tmpLine[burstIdx] = ct;
        lineBuf <= tmpLine;

        Bool lastBeat = (burstIdx == fromInteger(iL2Line - 1));
        if (lastBeat)
            state <= L2_FILL_WRITE;
        else
            burstIdx <= burstIdx + 1;
    endrule

    // ---- Fill: write line into BRAM and respond ----
    rule doFillWrite (state == L2_FILL_WRITE);
        let si = l2SetIdx(activeReq.addr);
        let t  = l2Tag(activeReq.addr);

        Vector#(l2LineSize, CacheTile) lineData = lineBuf;
        Bool makeDirty = False;

        if (activeReq.reqType == CacheReq_Write) begin
            let start = l1SubStart(activeReq.addr);
            for (Integer i = 0; i < iL1Line; i = i + 1)
                if (activeReq.writeMask[i] == 1)
                    lineData[start + fromInteger(i)] = activeReq.data[i];
            makeDirty = True;
        end

        dataBrams[activeWay].b.put(True, si, lineData);
        tagArray[pack(activeWay)].upd(si, L2TagEntry { valid: True, dirty: makeDirty, tag: t });
        l2TouchLRU(si, activeWay);

        deadTiles[pack(activeWay)].upd(si, activeReq.deadMask);

        if (savedVictimWasValid) begin
            if (wasReadSinceInstall[pack(activeWay)].sub(si))
                ctr_useful_evictions <= ctr_useful_evictions + 1;
            else
                ctr_dead_evictions <= ctr_dead_evictions + 1;
            ctr_clean_evictions <= ctr_clean_evictions + 1;
            if (ctr_cur_valid_lines < fromInteger(iNumSets * iNumWays))
                ctr_conflict_evictions <= ctr_conflict_evictions + 1;
        end

        wasReadSinceInstall[pack(activeWay)].upd(si, False);

        if (!savedVictimWasValid)
            ctr_cur_valid_lines <= ctr_cur_valid_lines + 1;
        if (makeDirty)
            ctr_cur_dirty_lines <= ctr_cur_dirty_lines + 1;

        UInt#(32) projectedValid = ctr_cur_valid_lines + (savedVictimWasValid ? 0 : 1);
        if (projectedValid > ctr_peak_valid_lines)
            ctr_peak_valid_lines <= projectedValid;

        if (activeReq.reqType == CacheReq_Read) begin
            let start = l1SubStart(activeReq.addr);
            Vector#(l1LineSize, CacheTile) sub = ?;
            for (Integer i = 0; i < iL1Line; i = i + 1)
                sub[i] = lineData[start + fromInteger(i)];
            portRespQs[grantedPort].enq(CacheLineResp { data: sub, txn: activeReq.txn });
        end else begin
            portRespQs[grantedPort].enq(CacheLineResp { data: replicate(defaultCacheTile()), txn: activeReq.txn });
        end

        state <= L2_IDLE;
    endrule

    // ============================================================
    // Interface
    // ============================================================

    Vector#(numPorts, Server#(CacheLineReq#(l1LineSize), CacheLineResp#(l1LineSize))) fromL1Ifc;
    for (Integer p = 0; p < iNumPorts; p = p + 1) begin
        fromL1Ifc[p] = interface Server;
            interface Put request;
                method Action put(CacheLineReq#(l1LineSize) req);
                    portReqQs[p].enq(req);
                endmethod
            endinterface
            interface Get response;
                method ActionValue#(CacheLineResp#(l1LineSize)) get();
                    let r = portRespQs[p].first; portRespQs[p].deq;
                    return r;
                endmethod
            endinterface
        endinterface;
    end

    interface fromL1      = fromL1Ifc;
    interface toOffChip_Data = axiDataBuf.ifc_M;
    interface toOffChip_Meta = axiMetaBuf.ifc_M;

    // PMU reads reserve a frame-chain burst; writes reserve individual tiles.
    method Bool offchip_read_credit_wanted() = (state == L2_FILL_AXI_ADDR
        && !(activeReq.reqType == CacheReq_Write && activeReq.writeMask == ~0));
    method Bool offchip_write_credit_wanted() = (state == L2_EVICT_AXI_DATA);
    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod

    method Bit#(4) dbg_l2_state() = pack(state);
    method Bit#(TAdd#(numPorts,numPorts)) dbg_portQ_status();
        Bit#(TAdd#(numPorts,numPorts)) v = 0;
        for (Integer p = 0; p < iNumPorts; p = p + 1) begin
            v[2*p]   = pack(portReqQs[p].notEmpty);
            v[2*p+1] = pack(portReqQs[p].notFull);
        end
        return v;
    endmethod

    method Action displayStats();
        UInt#(32) total_reads  = ctr_read_hits + ctr_read_misses;
        UInt#(32) total_writes = ctr_write_hits + ctr_write_misses;
        UInt#(32) total_accesses = total_reads + total_writes;
        UInt#(32) total_hits = ctr_read_hits + ctr_write_hits;
        UInt#(32) capacity = fromInteger(iL2Line * iNumSets * iNumWays);
        UInt#(32) total_lines = fromInteger(iNumSets * iNumWays);
        UInt#(32) cur_valid = ctr_cur_valid_lines;
        UInt#(32) cur_dirty = ctr_cur_dirty_lines;
        UInt#(32) total_replacements = ctr_evictions + ctr_clean_evictions;
        UInt#(32) peak_tiles = ctr_peak_valid_lines * fromInteger(iL2Line);
        UInt#(32) wasted = (capacity > peak_tiles) ? (capacity - peak_tiles) : 0;
        $display("+----------------------------------------------------------");
        $display("| L2 Cache (Shared)  (%0d tiles, %0d-way, %0d sets, %0d tiles/line)",
                 capacity, iNumWays, iNumSets, iL2Line);
        $display("+----------------------------------------------------------");
        $display("| Reads:       %6d  (hits: %0d, misses: %0d)", total_reads, ctr_read_hits, ctr_read_misses);
        if (total_reads > 0)
            $display("|   Read hit rate:  %0d%%", ctr_read_hits * 100 / l2StatsDenominator(total_reads));
        $display("| Writes:      %6d  (hits: %0d, misses: %0d)", total_writes, ctr_write_hits, ctr_write_misses);
        if (total_writes > 0)
            $display("|   Write hit rate: %0d%%", ctr_write_hits * 100 / l2StatsDenominator(total_writes));
        if (total_accesses > 0)
            $display("| Overall hit rate: %0d%%", total_hits * 100 / l2StatsDenominator(total_accesses));
        UInt#(32) total_misses = ctr_read_misses + ctr_write_misses;
        UInt#(32) cold_misses = ctr_cold_read_misses + ctr_cold_write_misses;
        UInt#(32) cap_misses  = total_misses - cold_misses;
        if (total_misses > 0) begin
            $display("| Cold-start misses: %0d  (%0d read + %0d write, %0d%% of misses)",
                     cold_misses, ctr_cold_read_misses, ctr_cold_write_misses,
                     cold_misses * 100 / l2StatsDenominator(total_misses));
            $display("| Capacity misses:   %0d  (%0d%% of misses)",
                     cap_misses, cap_misses * 100 / l2StatsDenominator(total_misses));
        end
        $display("| Evictions:   %6d dirty + %0d clean = %0d replacements",
                 ctr_evictions, ctr_clean_evictions, total_replacements);
        if (total_replacements > 0) begin
            $display("|   Conflict:      %0d / %0d  (replaced data with empty space elsewhere)",
                     ctr_conflict_evictions, total_replacements);
            $display("|   Read before eviction: %0d / %0d  (%0d%% useful)",
                     ctr_useful_evictions, total_replacements,
                     ctr_useful_evictions * 100 / l2StatsDenominator(total_replacements));
        end
        $display("| L2 lines cleaned by per-tile dead tracking: %0d", ctr_lines_cleaned_by_hint);
        $display("|   (dirty L2 lines downgraded to clean once all tiles marked dead,");
        $display("|    preventing unnecessary L2-to-off-chip writebacks on future eviction)");
        $display("| Cycles:      %6d total, %0d busy (%0d%% utilization)",
                 ctr_total_cycles, ctr_busy_cycles,
                 (ctr_total_cycles > 0) ? (ctr_busy_cycles * 100 / l2StatsDenominator(ctr_total_cycles)) : 0);
        $display("| Per-port requests:");
        for (Integer p = 0; p < iNumPorts; p = p + 1)
            $display("|   Port %0d: %0d requests", p, ctr_port_reqs[p]);
        if (total_accesses > 0)
            $display("| Avg cycles/access: %0d", ctr_busy_cycles / l2StatsDenominator(total_accesses));
        $display("+--");
        $display("| Storage utilization:");
        $display("|   Valid lines (end):  %0d / %0d  (%0d / %0d tiles)",
                 cur_valid, total_lines, cur_valid * fromInteger(iL2Line), capacity);
        $display("|   Dirty lines (end):  %0d", cur_dirty);
        $display("|   Peak valid lines:   %0d / %0d  (%0d%% peak utilization)",
                 ctr_peak_valid_lines, total_lines,
                 (total_lines > 0) ? (ctr_peak_valid_lines * 100 / l2StatsDenominator(total_lines)) : 0);
        $display("|   Wasted capacity:    %0d / %0d tiles never used (%0d%%)",
                 wasted, capacity,
                 (capacity > 0) ? (wasted * 100 / l2StatsDenominator(capacity)) : 0);
        $display("+----------------------------------------------------------");
    endmethod

endmodule

// ================================================================
// L2 Cache Bypass — passes requests directly to off-chip memory
//
// Use when L2 caching is not desired (e.g. numSets = 0, or to
// measure baseline off-chip latency). Arbitrates among L1 ports
// round-robin and translates CacheLineReq into l1LineSize-beat
// AXI4 bursts. No tag arrays, no BRAMs, no initialization delay.
//
// Ensure off-chip pageSize >= l1LineSize so bursts don't cross
// page boundaries.
// ================================================================

module mkL2CacheBypass (L2Cache#(l2LineSize, l1LineSize, numSets, numWays, numPorts))
    provisos (
        Add#(1, _c, numPorts),
        Add#(1, _d, l1LineSize),
        Add#(AXI_Data_Width, 0, SizeOf#(Tile)),
        Mul#(l1LineSize, SizeOf#(CacheTile), l1LineBits),
        Bits#(Vector#(l1LineSize, CacheTile), l1LineBits)
    );

    Integer iNumPorts = valueOf(numPorts);
    Integer iL1Line   = valueOf(l1LineSize);

    // ============================================================
    // Per-port FIFOs
    // ============================================================

    Vector#(numPorts, FIFOF#(CacheLineReq#(l1LineSize)))  portReqQs  <- replicateM(mkFIFOF);
    Vector#(numPorts, FIFOF#(CacheLineResp#(l1LineSize))) portRespQs <- replicateM(mkFIFOF);

    // ============================================================
    // Round-robin pointer
    // ============================================================

    Reg#(UInt#(TLog#(numPorts))) rrPtr <- mkReg(0);

    // ============================================================
    // AXI4 buffers
    // ============================================================

    AXI4_Buffer_IFC#(AXI_Id_Width, AXI_Addr_Width, AXI_Data_Width, AXI_User_Width)
        axiDataBuf <- mkAXI4_Buffer;
    AXI4_Buffer_IFC#(AXI_Id_Width, AXI_Addr_Width, AXI_Meta_Width, AXI_User_Width)
        axiMetaBuf <- mkAXI4_Buffer;

    // ============================================================
    // State
    // ============================================================

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    Reg#(L2BypassState)                            state       <- mkReg(BP_IDLE);
    Reg#(UInt#(TLog#(numPorts)))                   grantedPort <- mkReg(0);
    Reg#(CacheLineReq#(l1LineSize))                activeReq   <- mkRegU;
    Reg#(UInt#(TAdd#(TLog#(l1LineSize), 1)))       burstIdx    <- mkReg(0);
    Reg#(Vector#(l1LineSize, CacheTile))           lineBuf     <- mkRegU;

    // Performance counters
    Reg#(UInt#(32)) ctr_reads        <- mkReg(0);
    Reg#(UInt#(32)) ctr_writes       <- mkReg(0);
    Reg#(UInt#(32)) ctr_total_cycles <- mkReg(0);
    Reg#(UInt#(32)) ctr_busy_cycles  <- mkReg(0);
    Vector#(numPorts, Reg#(UInt#(32))) ctr_port_reqs <- replicateM(mkReg(0));

    // ============================================================
    // Helpers
    // ============================================================

    function Bit#(AXI_Addr_Width) toAxiAddr(VirtualAddr a);
        Bit#(VAddrWidth) raw = pack(a);
        return zeroExtend(raw) << valueOf(TLog#(TDiv#(SizeOf#(Tile), 8)));
    endfunction

    function AXI4_Size tileAxiSize();
        return fv_num_bytes_to_AXI4_Size(fromInteger(valueOf(TDiv#(SizeOf#(Tile), 8))));
    endfunction

    // ============================================================
    // Cycle counting
    // ============================================================

    (* no_implicit_conditions, fire_when_enabled *)
    rule bpCountCycles;
        ctr_total_cycles <= ctr_total_cycles + 1;
        if (state != BP_IDLE) ctr_busy_cycles <= ctr_busy_cycles + 1;
    endrule

    // ============================================================
    // Rules
    // ============================================================

    rule doArbitrate (state == BP_IDLE);
        Maybe#(UInt#(TLog#(numPorts))) selPort = tagged Invalid;
        CacheLineReq#(l1LineSize) selReq = ?;
        for (Integer i = 0; i < iNumPorts; i = i + 1) begin
            if (!isValid(selPort)) begin
                UInt#(TAdd#(TLog#(numPorts), 1)) wide = zeroExtend(rrPtr) + fromInteger(i);
                if (wide >= fromInteger(iNumPorts)) wide = wide - fromInteger(iNumPorts);
                UInt#(TLog#(numPorts)) idx = truncate(wide);
                if (portReqQs[idx].notEmpty) begin
                    selPort = tagged Valid idx;
                    selReq = portReqQs[idx].first;
                end
            end
        end

        if (selPort matches tagged Valid .idx) begin
            portReqQs[idx].deq;
            grantedPort <= idx;
            activeReq   <= selReq;
            UInt#(TAdd#(TLog#(numPorts), 1)) nxt = zeroExtend(idx) + 1;
            rrPtr <= (nxt >= fromInteger(iNumPorts)) ? 0 : truncate(nxt);
            ctr_port_reqs[idx] <= ctr_port_reqs[idx] + 1;

            if (selReq.reqType == CacheReq_Read)
                state <= BP_SEND_AXI_READ;
            else
                state <= BP_SEND_AXI_WRITE;
        end
    endrule

    // ---- Send AXI read address (credit-gated) ----
    rule doSendAxiRead (state == BP_SEND_AXI_READ && oc_rd_grant_w);
        let axiAddr = toAxiAddr(activeReq.addr);
        axiDataBuf.ifc_S.i_AR.enq(AXI4_AR {
            arid: 0, araddr: axiAddr,
            arlen: fromInteger(iL1Line - 1),
            arsize: tileAxiSize(),
            arburst: axburst_incr,
            arlock: axlock_normal,
            arcache: arcache_norm_noncache_nonbuf,
            arprot: 0, arqos: 0, arregion: 0, aruser: 0
        });
        axiMetaBuf.ifc_S.i_AR.enq(AXI4_AR {
            arid: 0, araddr: axiAddr,
            arlen: fromInteger(iL1Line - 1),
            arsize: axsize_4,
            arburst: axburst_incr,
            arlock: axlock_normal,
            arcache: arcache_norm_noncache_nonbuf,
            arprot: 0, arqos: 0, arregion: 0, aruser: 0
        });
        burstIdx <= 0;
        lineBuf  <= replicate(defaultCacheTile());
        ctr_reads <= ctr_reads + 1;
        state <= BP_READ_DATA;
    endrule

    // ---- Send AXI write address (credit-gated) ----
    rule doSendAxiWrite (state == BP_SEND_AXI_WRITE);
        let axiAddr = toAxiAddr(activeReq.addr);
        axiDataBuf.ifc_S.i_AW.enq(AXI4_AW {
            awid: 0, awaddr: axiAddr,
            awlen: fromInteger(iL1Line - 1),
            awsize: tileAxiSize(),
            awburst: axburst_incr,
            awlock: axlock_normal,
            awcache: awcache_norm_noncache_nonbuf,
            awprot: 0, awqos: 0, awregion: 0, awuser: 0
        });
        axiMetaBuf.ifc_S.i_AW.enq(AXI4_AW {
            awid: 0, awaddr: axiAddr,
            awlen: fromInteger(iL1Line - 1),
            awsize: axsize_4,
            awburst: axburst_incr,
            awlock: axlock_normal,
            awcache: awcache_norm_noncache_nonbuf,
            awprot: 0, awqos: 0, awregion: 0, awuser: 0
        });
        burstIdx <= 0;
        ctr_writes <= ctr_writes + 1;
        state <= BP_WRITE_DATA;
    endrule

    // ---- Read: receive burst data ----
    rule doReadData (state == BP_READ_DATA
                     && axiDataBuf.ifc_S.o_R.notEmpty
                     && axiMetaBuf.ifc_S.o_R.notEmpty);
        let rD = axiDataBuf.ifc_S.o_R.first; axiDataBuf.ifc_S.o_R.deq;
        let rM = axiMetaBuf.ifc_S.o_R.first; axiMetaBuf.ifc_S.o_R.deq;

        let {st, t_st, et} = unpackTileMeta(rM.rdata);
        let ct = CacheTile { t: unpack(rD.rdata), st: st, t_st: t_st, et: et };

        let tmpLine = lineBuf;
        tmpLine[burstIdx] = ct;
        lineBuf <= tmpLine;

        Bool lastBeat = (burstIdx == fromInteger(iL1Line - 1));
        if (lastBeat) begin
            portRespQs[grantedPort].enq(CacheLineResp { data: tmpLine, txn: activeReq.txn });
            state <= BP_IDLE;
        end else
            burstIdx <= burstIdx + 1;
    endrule

    // ---- Write: send burst data ----
    rule doWriteData (state == BP_WRITE_DATA && oc_wr_grant_w);
        let ct = activeReq.data[burstIdx];
        Bool last = (burstIdx == fromInteger(iL1Line - 1));

        axiDataBuf.ifc_S.i_W.enq(AXI4_W {
            wdata: pack(ct.t), wstrb: activeReq.writeMask[burstIdx] == 1 ? ~0 : 0, wlast: last, wuser: 0
        });
        axiMetaBuf.ifc_S.i_W.enq(AXI4_W {
            wdata: packTileMeta(ct.st, ct.t_st, ct.et), wstrb: activeReq.writeMask[burstIdx] == 1 ? ~0 : 0, wlast: last, wuser: 0
        });

        if (last)
            state <= BP_WRITE_RESP;
        else
            burstIdx <= burstIdx + 1;
    endrule

    // ---- Write: wait for B response ----
    rule doWriteResp (state == BP_WRITE_RESP
                      && axiDataBuf.ifc_S.o_B.notEmpty
                      && axiMetaBuf.ifc_S.o_B.notEmpty);
        axiDataBuf.ifc_S.o_B.deq;
        axiMetaBuf.ifc_S.o_B.deq;
        portRespQs[grantedPort].enq(CacheLineResp { data: replicate(defaultCacheTile()), txn: activeReq.txn });
        state <= BP_IDLE;
    endrule

    // ============================================================
    // Interface
    // ============================================================

    Vector#(numPorts, Server#(CacheLineReq#(l1LineSize), CacheLineResp#(l1LineSize))) fromL1Ifc;
    for (Integer p = 0; p < iNumPorts; p = p + 1) begin
        fromL1Ifc[p] = interface Server;
            interface Put request;
                method Action put(CacheLineReq#(l1LineSize) req);
                    portReqQs[p].enq(req);
                endmethod
            endinterface
            interface Get response;
                method ActionValue#(CacheLineResp#(l1LineSize)) get();
                    let r = portRespQs[p].first; portRespQs[p].deq;
                    return r;
                endmethod
            endinterface
        endinterface;
    end

    interface fromL1      = fromL1Ifc;
    interface toOffChip_Data = axiDataBuf.ifc_M;
    interface toOffChip_Meta = axiMetaBuf.ifc_M;

    method Bool offchip_read_credit_wanted() = (state == BP_SEND_AXI_READ);
    method Bool offchip_write_credit_wanted() = (state == BP_WRITE_DATA);
    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod

    method Bit#(4) dbg_l2_state() = zeroExtend(pack(state));
    method Bit#(TAdd#(numPorts,numPorts)) dbg_portQ_status();
        Bit#(TAdd#(numPorts,numPorts)) v = 0;
        for (Integer p = 0; p < iNumPorts; p = p + 1) begin
            v[2*p]   = pack(portReqQs[p].notEmpty);
            v[2*p+1] = pack(portReqQs[p].notFull);
        end
        return v;
    endmethod

    method Action displayStats();
        UInt#(32) total = ctr_reads + ctr_writes;
        $display("+----------------------------------------------------------");
        $display("| L2 Cache BYPASS  (no caching, direct to off-chip)");
        $display("+----------------------------------------------------------");
        $display("| Reads:   %6d", ctr_reads);
        $display("| Writes:  %6d", ctr_writes);
        $display("| Total:   %6d", total);
        $display("| Cycles:  %6d total, %0d busy (%0d%% utilization)",
                 ctr_total_cycles, ctr_busy_cycles,
                 (ctr_total_cycles > 0) ? (ctr_busy_cycles * 100 / l2StatsDenominator(ctr_total_cycles)) : 0);
        if (total > 0)
            $display("| Avg cycles/access: %0d", ctr_busy_cycles / l2StatsDenominator(total));
        $display("| Per-port requests:");
        for (Integer p = 0; p < iNumPorts; p = p + 1)
            $display("|   Port %0d: %0d requests", p, ctr_port_reqs[p]);
        $display("+----------------------------------------------------------");
    endmethod

endmodule

endpackage
