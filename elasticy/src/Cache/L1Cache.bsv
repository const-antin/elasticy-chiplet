package L1Cache;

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
import ConfigReg::*;

// ================================================================
// L1 Cache — write-back, parameterizable
//
// Numeric type parameters:
//   lineSize  — tiles per cache line (e.g. 4)
//   numSets   — number of sets (any positive integer)
//   numWays   — associativity
//
// Each BRAM word stores one full cache line: Vector#(lineSize, CacheTile).
// Tag/valid/dirty arrays are RegFile-based for scalable storage.
//
// BRAM reads take one cycle of latency (put in cycle N, read in cycle N+1).
// ================================================================

// ----------------------------------------------------------------
// Tag-store entry (per way per set)
// ----------------------------------------------------------------

typedef struct {
    Bool              valid;
    Bool              dirty;
    Bit#(tagBits)     tag;
} TagEntry#(numeric type tagBits) deriving (Bits, Eq, FShow);

// ----------------------------------------------------------------
// Internal state machine
// ----------------------------------------------------------------

typedef enum {
    S_READY,
    S_READ_HIT_BRAM,    // BRAM read issued for hit, waiting 1 cycle
    S_WRITE_HIT_BRAM,   // BRAM read issued for write-hit RMW, waiting 1 cycle
    S_WRITE_HIT_DONE,   // write the modified line back to BRAM
    S_EVICT_BRAM,       // BRAM read issued for dirty eviction, waiting 1 cycle
    S_EVICT_SEND,       // send dirty line to L2
    S_EVICT_ACK,        // wait for L2 write ack after eviction
    S_FILL_REQ,         // send fill request to L2
    S_FILL_WAIT,        // waiting for L2 fill response
    S_FLUSH_SCAN,       // scanning sets/ways for dirty lines
    S_FLUSH_BRAM,       // BRAM read for dirty flush line, waiting 1 cycle
    S_FLUSH_SEND        // sending dirty flush line to L2
} L1State deriving (Bits, Eq, FShow);

// ----------------------------------------------------------------
// Interface
// ----------------------------------------------------------------

interface L1Cache#(numeric type lineSize,
                   numeric type numSets,
                   numeric type numWays);

    interface Server#(L1ReadReq, CacheTile) read;
    interface Put#(L1WriteReq)              write;

    method Action flush();
    method Bool   flush_done();
    method Bool   busy();
    (* always_ready *)
    method Bit#(4) getState();
    (* always_ready *)
    method Bool l2ReqNotEmpty();
    (* always_ready *)
    method Bool l2RespNotEmpty();

    interface Client#(CacheLineReq#(lineSize), CacheLineResp#(lineSize)) toL2;

    method Action displayStats(UInt#(8) id);
endinterface

// A read must observe every write accepted before it. The two input queues
// otherwise permit pipelined reads to pass an older, still queued store.
typedef struct {
    L1ReadReq request;
    UInt#(64) preceding_writes;
} OrderedL1Read deriving (Bits, Eq, FShow);

// ----------------------------------------------------------------
// Module
// ----------------------------------------------------------------

module mkL1Cache (L1Cache#(lineSize, numSets, numWays))
    provisos (
        // Address decomposition — tag = all bits above line offset
        // Supports non-power-of-2 numSets via modulo indexing
        Log#(lineSize, offsetBits),
        Add#(offsetBits, tagBits, VAddrWidth),

        // BRAM
        Mul#(lineSize, SizeOf#(CacheTile), lineBits),
        Bits#(Vector#(lineSize, CacheTile), lineBits),
        Bits#(TagEntry#(tagBits), tagEntryBits),

        // Compiler needs
        Add#(1, _a, numWays),
        Add#(1, _b, lineSize),
        Log#(numWays, wayIdxBits),
        Add#(offsetBits, 0, TLog#(lineSize)),

        // truncate: TLog#(numSets) fits in tagBits
        Add#(offsetBits, _c, VAddrWidth),
        Add#(TLog#(numSets), _d, tagBits)
    );

    Integer iNumSets = valueOf(numSets);
    Integer iNumWays = valueOf(numWays);
    Integer iLineSize = valueOf(lineSize);

    // ============================================================
    // Storage — RegFile-based for scalable O(1) access
    // ============================================================

    Vector#(numWays, BRAM_DUAL_PORT#(Bit#(TLog#(numSets)), Vector#(lineSize, CacheTile)))
        dataBrams <- replicateM(mkBRAMCore2(iNumSets, False));

    Vector#(numWays, RegFile#(Bit#(TLog#(numSets)), TagEntry#(tagBits))) tagArray
        <- replicateM(mkRegFileFull);

    Vector#(numWays, RegFile#(Bit#(TLog#(numSets)), UInt#(TLog#(numWays)))) lruCounters
        <- replicateM(mkRegFileFull);

    Vector#(numWays, RegFile#(Bit#(TLog#(numSets)), Bool)) wasReadSinceInstall
        <- replicateM(mkRegFileFull);

    Vector#(numWays, RegFile#(Bit#(TLog#(numSets)), Bit#(lineSize))) deadTiles
        <- replicateM(mkRegFileFull);

    Reg#(Bool) l1_initialized <- mkReg(False);
    Reg#(Bit#(TLog#(numSets))) l1_initIdx <- mkReg(0);

    // ============================================================
    // FIFOs
    // ============================================================

    FIFOF#(OrderedL1Read)            readReqQ   <- mkFIFOF;
    Reg#(UInt#(64)) writesAccepted[2] <- mkCReg(2, 0);
    Reg#(UInt#(64)) writesCommitted <- mkReg(0);
    FIFOF#(CacheTile)                readRespQ  <- mkFIFOF;
    FIFOF#(L1WriteReq)               writeReqQ  <- mkFIFOF;
    FIFOF#(CacheLineReq#(lineSize))  l2ReqQ     <- mkFIFOF;
    FIFOF#(CacheLineResp#(lineSize)) l2RespQ    <- mkFIFOF;

    // ============================================================
    // State
    // ============================================================

    Reg#(L1State)      state          <- mkReg(S_READY);
    Reg#(Bool)         busyReg        <- mkConfigReg(False);
    Reg#(VirtualAddr)  pendingAddr    <- mkReg(unpack(0));
    Reg#(CacheTile)    pendingWData   <- mkReg(defaultCacheTile());
    Reg#(Bool)         pendingIsWrite <- mkReg(False);
    Reg#(Bool)         pendingMarkDead <- mkReg(False);

    Reg#(UInt#(TLog#(numWays))) activeWay <- mkReg(0);

    Reg#(Bool) flushReq      <- mkConfigReg(False);
    Reg#(Bool) flushDone_r   <- mkReg(False);

    // Performance counters
    Reg#(UInt#(32)) ctr_read_hits    <- mkReg(0);
    Reg#(UInt#(32)) ctr_read_misses  <- mkReg(0);
    Reg#(UInt#(32)) ctr_write_hits   <- mkReg(0);
    Reg#(UInt#(32)) ctr_write_misses <- mkReg(0);
    Reg#(UInt#(32)) ctr_evictions    <- mkReg(0);
    Reg#(UInt#(32)) ctr_total_cycles <- mkReg(0);
    Reg#(UInt#(32)) ctr_busy_cycles  <- mkReg(0);
    Reg#(UInt#(32)) ctr_peak_valid_lines   <- mkReg(0);
    Reg#(UInt#(32)) ctr_conflict_evictions <- mkReg(0);
    Reg#(UInt#(32)) ctr_clean_evictions    <- mkReg(0);
    Reg#(UInt#(32)) ctr_cold_read_misses   <- mkReg(0);
    Reg#(UInt#(32)) ctr_cold_write_misses  <- mkReg(0);
    Reg#(UInt#(32)) ctr_useful_evictions   <- mkReg(0);
    Reg#(UInt#(32)) ctr_dead_evictions     <- mkReg(0);
    Reg#(UInt#(32)) ctr_skipped_writebacks <- mkReg(0);
    Reg#(UInt#(TAdd#(TLog#(numSets), 1))) flushSet <- mkReg(0);

    // Running counters (replace iterative countValidLines/countDirtyLines)
    Reg#(UInt#(32)) ctr_cur_valid_lines <- mkReg(0);
    Reg#(UInt#(32)) ctr_cur_dirty_lines <- mkReg(0);

    // Saved state from tag lookups — avoids extra RegFile reads in later states
    Reg#(Bit#(tagBits)) savedVictimTagBits <- mkRegU;
    Reg#(Bool)          savedVictimWasValid <- mkReg(False);
    Reg#(Bool)          savedHitDirty       <- mkReg(False);
    Reg#(Bit#(tagBits)) savedFlushTagBits   <- mkRegU;

    // Write forwarding: when pipelining back-to-back writes to the same
    // cache line, Port A read returns stale data (dual-port BRAM undefined
    // for same-address read/write). This register holds the latest line.
    Reg#(Bool) writeFwd <- mkReg(False);
    Reg#(Vector#(lineSize, CacheTile)) writeFwdLine <- mkReg(replicate(defaultCacheTile()));
    Reg#(UInt#(TAdd#(TLog#(numWays), 1))) flushWay <- mkReg(0);

    // Fair read/write arbiter: prevents write-starvation of reads.
    // When True, reads get priority at S_READY; toggled after each dispatch.
    Reg#(Bool) rg_prefer_read <- mkReg(False);

    // ============================================================
    // Address decomposition (inline, using module's type params)
    // tag = all bits above offset; set = tag % numSets
    // ============================================================

    function Bit#(tagBits) addrTag(VirtualAddr a);
        Bit#(VAddrWidth) raw = pack(a);
        return raw[valueOf(VAddrWidth)-1 : valueOf(offsetBits)];
    endfunction

    function Bit#(TLog#(numSets)) addrSet(VirtualAddr a);
        Bit#(tagBits) upper = addrTag(a);
        return truncate(upper % fromInteger(iNumSets));
    endfunction

    function Bit#(offsetBits) addrOff(VirtualAddr a);
        return truncate(pack(a));
    endfunction

    function VirtualAddr rebuildAddr(Bit#(tagBits) tag);
        Bit#(offsetBits) z = 0;
        Bit#(VAddrWidth) raw = {tag, z};
        return unpack(raw);
    endfunction

    function Maybe#(UInt#(TLog#(numWays))) findWay(Bit#(TLog#(numSets)) si, Bit#(tagBits) t);
        Maybe#(UInt#(TLog#(numWays))) r = tagged Invalid;
        for (Integer w = 0; w < iNumWays; w = w + 1)
            if (tagArray[w].sub(si).valid && tagArray[w].sub(si).tag == t)
                r = tagged Valid fromInteger(w);
        return r;
    endfunction

    function UInt#(TLog#(numWays)) findVictim(Bit#(TLog#(numSets)) si);
        UInt#(TLog#(numWays)) v = 0;
        Bool gotInv = False;
        UInt#(TLog#(numWays)) maxL = 0;
        for (Integer w = 0; w < iNumWays; w = w + 1) begin
            if (!gotInv && !tagArray[w].sub(si).valid) begin
                v = fromInteger(w); gotInv = True;
            end else if (!gotInv && lruCounters[w].sub(si) >= maxL) begin
                maxL = lruCounters[w].sub(si); v = fromInteger(w);
            end
        end
        return v;
    endfunction

    function Action touchLRU(Bit#(TLog#(numSets)) si, UInt#(TLog#(numWays)) way);
        action
            for (Integer w = 0; w < iNumWays; w = w + 1)
                lruCounters[w].upd(si, (fromInteger(w) == way) ? 0
                                      : lruCounters[w].sub(si) + 1);
        endaction
    endfunction

    // ============================================================
    // Initialization — one set per cycle
    // ============================================================

    Bit#(lineSize) dtZero = 0;
    Bit#(lineSize) dtAllDead = ~dtZero;

    // A line whose every tile is dead has no live data left, so its writeback is
    // dropped. Under CACHE_NO_DEALLOC every dirty line is written back, giving
    // the plain-writeback baseline the dealloc variant is measured against.
    function Bool lineIsAllDead(Bit#(lineSize) mask);
`ifdef CACHE_NO_DEALLOC
        return False;
`else
        return (mask == dtAllDead);
`endif
    endfunction

    rule l1Init if (!l1_initialized);
        for (Integer w = 0; w < iNumWays; w = w + 1) begin
            tagArray[w].upd(l1_initIdx, TagEntry { valid: False, dirty: False, tag: 0 });
            lruCounters[w].upd(l1_initIdx, 0);
            wasReadSinceInstall[w].upd(l1_initIdx, False);
            deadTiles[w].upd(l1_initIdx, dtAllDead);
        end
        if (l1_initIdx == fromInteger(iNumSets - 1))
            l1_initialized <= True;
        l1_initIdx <= l1_initIdx + 1;
    endrule

    // ============================================================
    // Cycle counting
    // ============================================================

    (* no_implicit_conditions, fire_when_enabled *)
    rule countCycles;
        ctr_total_cycles <= ctr_total_cycles + 1;
        if (state != S_READY) ctr_busy_cycles <= ctr_busy_cycles + 1;
        busyReg <= (state != S_READY);
    endrule

    // ============================================================
    // Rules — normal request handling
    // ============================================================

    Bool readReady = readReqQ.notEmpty
        && readReqQ.first.preceding_writes <= writesCommitted;

    rule doReadReq (state == S_READY && l1_initialized && readReady
                    && (rg_prefer_read || !writeReqQ.notEmpty));
        let req = readReqQ.first.request; readReqQ.deq;
        let si  = addrSet(req.addr);
        let t   = addrTag(req.addr);
        let hw  = findWay(si, t);

        pendingAddr     <= req.addr;
        pendingIsWrite  <= False;
        pendingMarkDead <= req.markDead;
        rg_prefer_read  <= False;

        if (hw matches tagged Valid .w) begin
            dataBrams[w].a.put(False, si, ?);
            activeWay <= w;
            touchLRU(si, w);
            state <= S_READ_HIT_BRAM;
            ctr_read_hits <= ctr_read_hits + 1;
            wasReadSinceInstall[pack(w)].upd(si, True);
        end else begin
            let victim = findVictim(si);
            activeWay <= victim;
            let ve = tagArray[pack(victim)].sub(si);
            savedVictimTagBits  <= ve.tag;
            savedVictimWasValid <= ve.valid;
            ctr_read_misses <= ctr_read_misses + 1;
            if (!ve.valid) ctr_cold_read_misses <= ctr_cold_read_misses + 1;
            if (ve.valid && ve.dirty) begin
                dataBrams[victim].a.put(False, si, ?);
                state <= S_EVICT_BRAM;
            end else begin
                state <= S_FILL_REQ;
            end
        end
    endrule

    rule doWriteReq (state == S_READY && l1_initialized && writeReqQ.notEmpty
                     && (!rg_prefer_read || !readReady));
        let req = writeReqQ.first; writeReqQ.deq;
        let si  = addrSet(req.addr);
        let t   = addrTag(req.addr);
        let hw  = findWay(si, t);

        pendingAddr     <= req.addr;
        pendingWData    <= req.data;
        pendingIsWrite  <= True;
        pendingMarkDead <= False;
        rg_prefer_read  <= True;

        writeFwd <= False;

        if (hw matches tagged Valid .w) begin
            dataBrams[w].a.put(False, si, ?);
            activeWay <= w;
            touchLRU(si, w);
            savedHitDirty <= tagArray[w].sub(si).dirty;
            state <= S_WRITE_HIT_BRAM;
            ctr_write_hits <= ctr_write_hits + 1;
        end else begin
            let victim = findVictim(si);
            activeWay <= victim;
            let ve = tagArray[pack(victim)].sub(si);
            savedVictimTagBits  <= ve.tag;
            savedVictimWasValid <= ve.valid;
            ctr_write_misses <= ctr_write_misses + 1;
            if (!ve.valid) ctr_cold_write_misses <= ctr_cold_write_misses + 1;
            if (ve.valid && ve.dirty) begin
                dataBrams[victim].a.put(False, si, ?);
                state <= S_EVICT_BRAM;
            end else begin
                state <= S_FILL_REQ;
            end
        end
    endrule

    // ---- Read hit: BRAM data ready, return tile AND pipeline next request ----
    rule doReadHitBram (state == S_READ_HIT_BRAM);
        let lineData = dataBrams[activeWay].a.read();
        let off = addrOff(pendingAddr);
        readRespQ.enq(lineData[off]);

`ifndef CACHE_NO_DEALLOC
        // A read that carried a dealloc marks its tile dead, which is what lets
        // doEvictBram drop the writeback later. Under CACHE_NO_DEALLOC the
        // marker is ignored so the cache behaves like a plain writeback cache.
        if (pendingMarkDead) begin
            let dSi = addrSet(pendingAddr);
            Bit#(lineSize) curDead = deadTiles[pack(activeWay)].sub(dSi);
            curDead[off] = 1'b1;
            deadTiles[pack(activeWay)].upd(dSi, curDead);
        end
`endif

        if (readReady) begin
            let req = readReqQ.first.request; readReqQ.deq;
            let si  = addrSet(req.addr);
            let t   = addrTag(req.addr);
            let hw  = findWay(si, t);

            pendingAddr     <= req.addr;
            pendingIsWrite  <= False;
            pendingMarkDead <= req.markDead;

            if (hw matches tagged Valid .w) begin
                dataBrams[w].a.put(False, si, ?);
                activeWay <= w;
                touchLRU(si, w);
                ctr_read_hits <= ctr_read_hits + 1;
                wasReadSinceInstall[pack(w)].upd(si, True);
            end else begin
                let victim = findVictim(si);
                activeWay <= victim;
                let ve = tagArray[pack(victim)].sub(si);
                savedVictimTagBits  <= ve.tag;
                savedVictimWasValid <= ve.valid;
                ctr_read_misses <= ctr_read_misses + 1;
                if (!ve.valid) ctr_cold_read_misses <= ctr_cold_read_misses + 1;
                if (ve.valid && ve.dirty) begin
                    dataBrams[victim].a.put(False, si, ?);
                    state <= S_EVICT_BRAM;
                end else
                    state <= S_FILL_REQ;
            end
        end else if (writeReqQ.notEmpty && !readReady) begin
            let req = writeReqQ.first; writeReqQ.deq;
            let si  = addrSet(req.addr);
            let t   = addrTag(req.addr);
            let hw  = findWay(si, t);

            pendingAddr     <= req.addr;
            pendingWData    <= req.data;
            pendingIsWrite  <= True;
            pendingMarkDead <= False;
            writeFwd        <= False;

            if (hw matches tagged Valid .w) begin
                dataBrams[w].a.put(False, si, ?);
                activeWay <= w;
                touchLRU(si, w);
                savedHitDirty <= tagArray[w].sub(si).dirty;
                state <= S_WRITE_HIT_BRAM;
                ctr_write_hits <= ctr_write_hits + 1;
            end else begin
                let victim = findVictim(si);
                activeWay <= victim;
                let ve = tagArray[pack(victim)].sub(si);
                savedVictimTagBits  <= ve.tag;
                savedVictimWasValid <= ve.valid;
                ctr_write_misses <= ctr_write_misses + 1;
                if (!ve.valid) ctr_cold_write_misses <= ctr_cold_write_misses + 1;
                if (ve.valid && ve.dirty) begin
                    dataBrams[victim].a.put(False, si, ?);
                    state <= S_EVICT_BRAM;
                end else
                    state <= S_FILL_REQ;
            end
        end else begin
            state <= S_READY;
        end
    endrule

    // ---- Write hit: BRAM data ready, RMW AND pipeline next write ----
    rule doWriteHitBram (state == S_WRITE_HIT_BRAM);
        Vector#(lineSize, CacheTile) lineData =
            writeFwd ? writeFwdLine : dataBrams[activeWay].a.read();
        let off = addrOff(pendingAddr);
        lineData[off] = pendingWData;

        let si = addrSet(pendingAddr);
        dataBrams[activeWay].b.put(True, si, lineData);
        writesCommitted <= writesCommitted + 1;

        Bit#(lineSize) curDead = deadTiles[pack(activeWay)].sub(si);
        curDead[off] = 1'b0;
        deadTiles[pack(activeWay)].upd(si, curDead);

        if (!savedHitDirty) ctr_cur_dirty_lines <= ctr_cur_dirty_lines + 1;
        tagArray[pack(activeWay)].upd(si, TagEntry {
            valid: True, dirty: True, tag: addrTag(pendingAddr)
        });

        if (writeReqQ.notEmpty && !readReady) begin
            let req = writeReqQ.first; writeReqQ.deq;
            let si2 = addrSet(req.addr);
            let t2  = addrTag(req.addr);
            let hw2 = findWay(si2, t2);

            pendingAddr     <= req.addr;
            pendingWData    <= req.data;
            pendingIsWrite  <= True;
            pendingMarkDead <= False;

            if (hw2 matches tagged Valid .w2) begin
                activeWay <= w2;
                touchLRU(si2, w2);
                savedHitDirty <= tagArray[w2].sub(si2).dirty;
                ctr_write_hits <= ctr_write_hits + 1;
                if (w2 == activeWay && si2 == si) begin
                    writeFwd     <= True;
                    writeFwdLine <= lineData;
                end else begin
                    dataBrams[w2].a.put(False, si2, ?);
                    writeFwd <= False;
                end
            end else begin
                writeFwd <= False;
                let victim = findVictim(si2);
                activeWay <= victim;
                let ve = tagArray[pack(victim)].sub(si2);
                savedVictimTagBits  <= ve.tag;
                savedVictimWasValid <= ve.valid;
                ctr_write_misses <= ctr_write_misses + 1;
                if (!ve.valid) ctr_cold_write_misses <= ctr_cold_write_misses + 1;
                if (ve.valid && ve.dirty) begin
                    dataBrams[victim].a.put(False, si2, ?);
                    state <= S_EVICT_BRAM;
                end else
                    state <= S_FILL_REQ;
            end
        end else begin
            writeFwd <= False;
            state <= S_READY;
        end
    endrule

    // ---- Eviction: BRAM data ready for dirty victim ----
    rule doEvictBram (state == S_EVICT_BRAM);
        let evictLine = dataBrams[activeWay].a.read();
        let si = addrSet(pendingAddr);
        Bool skipWriteback = lineIsAllDead(deadTiles[pack(activeWay)].sub(si));

        ctr_evictions <= ctr_evictions + 1;
        if (ctr_cur_valid_lines < fromInteger(iNumSets * iNumWays))
            ctr_conflict_evictions <= ctr_conflict_evictions + 1;

        if (!skipWriteback) begin
            let evictAddr = rebuildAddr(savedVictimTagBits);
            l2ReqQ.enq(CacheLineReq {
                reqType: CacheReq_Write,
                addr:    evictAddr,
                data:    evictLine,
                deadMask: deadTiles[pack(activeWay)].sub(si)
            });
        end else
            ctr_skipped_writebacks <= ctr_skipped_writebacks + 1;

        if (wasReadSinceInstall[pack(activeWay)].sub(si))
            ctr_useful_evictions <= ctr_useful_evictions + 1;
        else
            ctr_dead_evictions <= ctr_dead_evictions + 1;
        tagArray[pack(activeWay)].upd(si, TagEntry { valid: False, dirty: False, tag: 0 });
        ctr_cur_valid_lines <= ctr_cur_valid_lines - 1;
        ctr_cur_dirty_lines <= ctr_cur_dirty_lines - 1;
        savedVictimWasValid <= False;
        state <= skipWriteback ? S_FILL_REQ : S_EVICT_ACK;
    endrule

    // ---- Wait for L2 write ack, then issue fill ----
    rule doEvictAck (state == S_EVICT_ACK && l2RespQ.notEmpty);
        l2RespQ.deq;
        state <= S_FILL_REQ;
    endrule

    // ---- Send fill (read) request to L2 ----
    rule doFillReq (state == S_FILL_REQ);
        let si = addrSet(pendingAddr);
        let t  = addrTag(pendingAddr);
        let lineAddr = rebuildAddr(t);

        Bit#(lineSize) fillDeadMask = 0;
        if (pendingMarkDead)
            fillDeadMask[addrOff(pendingAddr)] = 1'b1;

        l2ReqQ.enq(CacheLineReq {
            reqType: CacheReq_Read,
            addr:    lineAddr,
            data:    replicate(defaultCacheTile()),
            deadMask: fillDeadMask
        });
        state <= S_FILL_WAIT;
    endrule

    // ---- Receive fill response from L2 ----
    rule doFillWait (state == S_FILL_WAIT && l2RespQ.notEmpty);
        let resp = l2RespQ.first; l2RespQ.deq;
        let si   = addrSet(pendingAddr);
        let t    = addrTag(pendingAddr);

        Vector#(lineSize, CacheTile) lineData = resp.data;
        Bool makeDirty = False;

        if (pendingIsWrite) begin
            let off = addrOff(pendingAddr);
            lineData[off] = pendingWData;
            makeDirty = True;
        end

        dataBrams[activeWay].b.put(True, si, lineData);

        Bit#(lineSize) newDead = dtAllDead;
        if (pendingIsWrite)
            newDead[addrOff(pendingAddr)] = 1'b0;
        deadTiles[pack(activeWay)].upd(si, newDead);

        tagArray[pack(activeWay)].upd(si, TagEntry {
            valid: True,
            dirty: makeDirty,
            tag:   t
        });
        touchLRU(si, activeWay);

        if (savedVictimWasValid) begin
            if (wasReadSinceInstall[pack(activeWay)].sub(si))
                ctr_useful_evictions <= ctr_useful_evictions + 1;
            else
                ctr_dead_evictions <= ctr_dead_evictions + 1;
            ctr_clean_evictions <= ctr_clean_evictions + 1;
            if (ctr_cur_valid_lines < fromInteger(iNumSets * iNumWays))
                ctr_conflict_evictions <= ctr_conflict_evictions + 1;
        end

        wasReadSinceInstall[pack(activeWay)].upd(si, !pendingIsWrite);

        if (!savedVictimWasValid)
            ctr_cur_valid_lines <= ctr_cur_valid_lines + 1;
        if (makeDirty)
            ctr_cur_dirty_lines <= ctr_cur_dirty_lines + 1;

        UInt#(32) projectedValid = ctr_cur_valid_lines + (savedVictimWasValid ? 0 : 1);
        if (projectedValid > ctr_peak_valid_lines)
            ctr_peak_valid_lines <= projectedValid;

        if (pendingIsWrite) begin
            writesCommitted <= writesCommitted + 1;
            state <= S_READY;
        end else begin
            readRespQ.enq(lineData[addrOff(pendingAddr)]);
            state <= S_READY;
        end
    endrule

    // ============================================================
    // Rules — flush
    // ============================================================

    rule doFlushStart (state == S_READY && l1_initialized && flushReq && !flushDone_r);
        flushSet <= 0;
        flushWay <= 0;
        state <= S_FLUSH_SCAN;
    endrule

    rule doFlushScan (state == S_FLUSH_SCAN);
        let s = flushSet;
        let w = flushWay;

        if (s >= fromInteger(iNumSets)) begin
            flushDone_r <= True;
            flushReq    <= False;
            state       <= S_READY;
        end else begin
            UInt#(TLog#(numWays)) wIdx = truncate(w);
            Bit#(TLog#(numSets))  sIdx = truncate(pack(s));
            let te = tagArray[pack(wIdx)].sub(sIdx);
            if (te.valid && te.dirty) begin
                activeWay <= wIdx;
                savedFlushTagBits <= te.tag;
                dataBrams[wIdx].a.put(False, sIdx, ?);
                state <= S_FLUSH_BRAM;
            end else begin
                if (w + 1 >= fromInteger(iNumWays)) begin
                    flushWay <= 0; flushSet <= s + 1;
                end else
                    flushWay <= w + 1;
            end
        end
    endrule

    rule doFlushBram (state == S_FLUSH_BRAM);
        let evictLine = dataBrams[activeWay].a.read();
        Bit#(TLog#(numSets)) si = truncate(pack(flushSet));
        Bool skipWriteback = lineIsAllDead(deadTiles[pack(activeWay)].sub(si));

        if (!skipWriteback) begin
            let evictAddr = rebuildAddr(savedFlushTagBits);
            l2ReqQ.enq(CacheLineReq {
                reqType: CacheReq_Write,
                addr:    evictAddr,
                data:    evictLine,
                deadMask: deadTiles[pack(activeWay)].sub(si)
            });
        end else
            ctr_skipped_writebacks <= ctr_skipped_writebacks + 1;

        tagArray[pack(activeWay)].upd(si, TagEntry {
            valid: True, dirty: False, tag: savedFlushTagBits
        });
        ctr_cur_dirty_lines <= ctr_cur_dirty_lines - 1;

        if (skipWriteback) begin
            let s = flushSet;
            let w = flushWay;
            if (w + 1 >= fromInteger(iNumWays)) begin
                flushWay <= 0; flushSet <= s + 1;
            end else
                flushWay <= w + 1;
            state <= S_FLUSH_SCAN;
        end else
            state <= S_FLUSH_SEND;
    endrule

    rule doFlushSend (state == S_FLUSH_SEND && l2RespQ.notEmpty);
        l2RespQ.deq;
        let s = flushSet;
        let w = flushWay;
        if (w + 1 >= fromInteger(iNumWays)) begin
            flushWay <= 0; flushSet <= s + 1;
        end else
            flushWay <= w + 1;
        state <= S_FLUSH_SCAN;
    endrule

    // ============================================================
    // Interface
    // ============================================================

    interface Server read;
        interface Put request;
            method Action put(L1ReadReq req);
                readReqQ.enq(OrderedL1Read {
                    request: req, preceding_writes: writesAccepted[1] });
            endmethod
        endinterface
        interface Get response;
            method ActionValue#(CacheTile) get();
                let v = readRespQ.first; readRespQ.deq;
                return v;
            endmethod
        endinterface
    endinterface

    interface Put write;
        method Action put(L1WriteReq req);
            writeReqQ.enq(req);
            writesAccepted[0] <= writesAccepted[0] + 1;
        endmethod
    endinterface

    method Action flush() if (!flushReq);
        flushReq    <= True;
        flushDone_r <= False;
    endmethod

    method Bool flush_done();
        return flushDone_r;
    endmethod

    method Bool busy();
        return busyReg;
    endmethod

    method Bit#(4) getState() = pack(state);

    method Bool l2ReqNotEmpty() = l2ReqQ.notEmpty;

    method Bool l2RespNotEmpty() = l2RespQ.notEmpty;

    interface Client toL2;
        interface Get request;
            method ActionValue#(CacheLineReq#(lineSize)) get();
                let r = l2ReqQ.first; l2ReqQ.deq;
                return r;
            endmethod
        endinterface
        interface Put response;
            method Action put(CacheLineResp#(lineSize) resp);
                l2RespQ.enq(resp);
            endmethod
        endinterface
    endinterface

    method Action displayStats(UInt#(8) id);
        UInt#(32) total_reads  = ctr_read_hits + ctr_read_misses;
        UInt#(32) total_writes = ctr_write_hits + ctr_write_misses;
        UInt#(32) total_accesses = total_reads + total_writes;
        UInt#(32) total_hits = ctr_read_hits + ctr_write_hits;
        UInt#(32) capacity = fromInteger(iLineSize * iNumSets * iNumWays);
        UInt#(32) total_lines = fromInteger(iNumSets * iNumWays);
        UInt#(32) cur_valid = ctr_cur_valid_lines;
        UInt#(32) cur_dirty = ctr_cur_dirty_lines;
        UInt#(32) total_replacements = ctr_evictions + ctr_clean_evictions;
        UInt#(32) dirty_sent_to_l2 = (ctr_evictions > ctr_skipped_writebacks)
                                     ? (ctr_evictions - ctr_skipped_writebacks) : 0;
        UInt#(32) peak_tiles = ctr_peak_valid_lines * fromInteger(iLineSize);
        UInt#(32) wasted = (capacity > peak_tiles) ? (capacity - peak_tiles) : 0;
        $display("+----------------------------------------------------------");
        $display("| L1 Cache [PMU %0d]  (%0d tiles, %0d-way, %0d sets, %0d tiles/line)",
                 id, capacity, iNumWays, iNumSets, iLineSize);
        $display("+----------------------------------------------------------");
        $display("| Reads:       %6d  (hits: %0d, misses: %0d)", total_reads, ctr_read_hits, ctr_read_misses);
        if (total_reads > 0)
            $display("|   Read hit rate:  %0d%%", ctr_read_hits * 100 / total_reads);
        $display("| Writes:      %6d  (hits: %0d, misses: %0d)", total_writes, ctr_write_hits, ctr_write_misses);
        if (total_writes > 0)
            $display("|   Write hit rate: %0d%%", ctr_write_hits * 100 / total_writes);
        if (total_accesses > 0)
            $display("| Overall hit rate: %0d%%", total_hits * 100 / total_accesses);
        UInt#(32) total_misses = ctr_read_misses + ctr_write_misses;
        UInt#(32) cold_misses = ctr_cold_read_misses + ctr_cold_write_misses;
        UInt#(32) cap_misses  = total_misses - cold_misses;
        if (total_misses > 0) begin
            $display("| Cold-start misses: %0d  (%0d read + %0d write, %0d%% of misses)",
                     cold_misses, ctr_cold_read_misses, ctr_cold_write_misses,
                     cold_misses * 100 / total_misses);
            $display("| Capacity misses:   %0d  (%0d%% of misses)",
                     cap_misses, cap_misses * 100 / total_misses);
        end
        $display("+--");
        $display("| Eviction & writeback breakdown:");
        $display("|   Lines replaced:      %0d  (%0d dirty + %0d clean)",
                 total_replacements, ctr_evictions, ctr_clean_evictions);
        if (total_replacements > 0) begin
            $display("|   Conflict evictions:  %0d / %0d  (replaced data while empty sets existed)",
                     ctr_conflict_evictions, total_replacements);
            $display("|   Read before evict:   %0d / %0d  (%0d%% of evicted lines were read at least once)",
                     ctr_useful_evictions, total_replacements,
                     ctr_useful_evictions * 100 / total_replacements);
        end
        $display("|   Dirty writebacks to L2:  %0d  (dirty lines actually sent to L2)",
                 dirty_sent_to_l2);
        $display("|   Dropped (dead) dirty:    %0d  (deallocated data, writeback suppressed)",
                 ctr_skipped_writebacks);
        if (ctr_evictions > 0)
            $display("|   Writeback suppression:   %0d%%  (%0d of %0d dirty evictions dropped)",
                     ctr_skipped_writebacks * 100 / ctr_evictions,
                     ctr_skipped_writebacks, ctr_evictions);
        $display("+--");
        $display("| Cycles:      %6d total, %0d busy (%0d%% utilization)",
                 ctr_total_cycles, ctr_busy_cycles,
                 (ctr_total_cycles > 0) ? (ctr_busy_cycles * 100 / ctr_total_cycles) : 0);
        if (total_accesses > 0)
            $display("| Avg cycles/access: %0d", ctr_total_cycles / total_accesses);
        $display("+--");
        $display("| Storage utilization:");
        $display("|   Valid lines (end):  %0d / %0d  (%0d / %0d tiles)",
                 cur_valid, total_lines, cur_valid * fromInteger(iLineSize), capacity);
        $display("|   Dirty lines (end):  %0d", cur_dirty);
        $display("|   Peak valid lines:   %0d / %0d  (%0d%% peak utilization)",
                 ctr_peak_valid_lines, total_lines,
                 (total_lines > 0) ? (ctr_peak_valid_lines * 100 / total_lines) : 0);
        $display("|   Wasted capacity:    %0d / %0d tiles never used (%0d%%)",
                 wasted, capacity,
                 (capacity > 0) ? (wasted * 100 / capacity) : 0);
        $display("+----------------------------------------------------------");
    endmethod

endmodule

endpackage
