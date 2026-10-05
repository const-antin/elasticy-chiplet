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

`ifdef DAM_RUNTIME_KNOBS
// DAM nodes read the cache limits once at reset (node_bridge.cpp): each
// endpoint's capacity is DAM_PMU_SETS sets of FRAMES_PER_SET tiles (0 = the
// built SETS), DAM_CACHE_L1_PERCENT of it stays in this L1, and
// DAM_CACHE_HINTS selects whether deallocation hints are honored.
import "BDPI" dam_pmu_sets_limit = function ActionValue#(Bit#(32)) l1BaseSets();
import "BDPI" dam_cache_l1_percent = function ActionValue#(Bit#(32)) l1Percent();
import "BDPI" dam_cache_hints = function ActionValue#(Bit#(32)) l1Hints();
`endif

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
    S_FLUSH_SEND,       // sending dirty flush line to L2
    S_COMPLETE_BRAM     // reading a partly valid line out before completing it
} L1State deriving (Bits, Eq, FShow);

// ----------------------------------------------------------------
// Interface
// ----------------------------------------------------------------

// Protect arithmetic evaluated before dynamic display guards.
(* noinline *)
function UInt#(32) cacheStatsDenominator(UInt#(32) count);
    return count == 0 ? 1 : count;
endfunction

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
    // One machine-readable record per L1, keyed by the owner's chip-wide
    // memory-endpoint coordinates (the DAM final-statistics dump).
    method Action displayTraffic(UInt#(16) x, UInt#(16) y);
endinterface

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
        Add#(TLog#(numSets), _d, tagBits),
        // run-time set count (rg_active_sets) extends to the tag width
        Add#(32, _e, tagBits)
    );

    Integer iNumSets = valueOf(numSets);
    Integer iNumWays = valueOf(numWays);
    Integer iLineSize = valueOf(lineSize);

    // Run-time limits. Only the first rg_active_sets sets are indexed (the
    // tag keeps every address bit above the line offset, so any set count up
    // to the built one is exact), and rg_hints gates every use of the
    // deallocation hints. Outside DAM nodes the build's geometry and
    // CACHE_NO_DEALLOC apply unchanged.
    Reg#(UInt#(32)) rg_active_sets <- mkConfigReg(fromInteger(iNumSets));
`ifdef CACHE_NO_DEALLOC
    Reg#(Bool) rg_hints <- mkConfigReg(False);
`else
    Reg#(Bool) rg_hints <- mkConfigReg(True);
`endif
`ifdef DAM_RUNTIME_KNOBS
    Reg#(Bool) rg_knobs_read <- mkReg(False);
    rule read_cache_knobs (!rg_knobs_read);
        let limit <- l1BaseSets;
        let percent <- l1Percent;
        let hints <- l1Hints;
        UInt#(32) base = limit == 0 ? fromInteger(valueOf(SETS)) : unpack(limit);
        UInt#(32) tiles = base * fromInteger(valueOf(FRAMES_PER_SET)) * unpack(percent) / 100;
        UInt#(32) set_tiles = fromInteger(iNumWays * iLineSize);
        if (tiles == 0 || tiles % set_tiles != 0 || tiles / set_tiles > fromInteger(iNumSets))
            $fatal(1, "L1: a %0d-tile run-time capacity is not a whole number of %0d-tile sets within the built %0d",
                   tiles, set_tiles, iNumSets);
        rg_active_sets <= tiles / set_tiles;
        rg_hints <= hints != 0;
        rg_knobs_read <= True;
    endrule
`endif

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

`ifdef CACHE_NO_FETCH_WA
    // Per-tile valid bits: the sectoring that makes no-fetch write allocation
    // safe. A line allocated by a write miss holds only the tiles actually
    // written, and anything that needs one of the others has to go and get
    // it. A line that arrived by fill is valid throughout.
    Vector#(numWays, RegFile#(Bit#(TLog#(numSets)), Bit#(lineSize))) validTiles
        <- replicateM(mkRegFileFull);
`endif

`ifdef CACHE_NO_FETCH_WA
    // One completion at a time, so the partly written line being preserved
    // across the fetch needs exactly one buffer rather than one per MSHR.
    // This deliberately serialises sector completions, but not independent
    // full-line misses. Writes to the completing line wait for its snapshot
    // to merge, so the fill cannot restore stale data over a newer write.
    Reg#(Bool) completionBusy <- mkReg(False);
    Reg#(Vector#(lineSize, CacheTile)) completionLine <- mkRegU;
    Reg#(Bit#(lineSize)) completionValid <- mkReg(0);
    Reg#(Bool) completionDirty <- mkReg(False);
    Reg#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) completionSlot <- mkReg(0);
`endif

    Reg#(Bool) l1_initialized <- mkReg(False);
    Reg#(Bit#(TLog#(numSets))) l1_initIdx <- mkReg(0);

    // ============================================================
    // FIFOs
    // ============================================================

    FIFOF#(L1ReadReq)                readReqQ   <- mkFIFOF;
    FIFOF#(CacheTile)                readRespQ  <- mkFIFOF;
    FIFOF#(L1WriteReq)               writeReqQ  <- mkFIFOF;
    FIFOF#(CacheLineReq#(lineSize))  l2ReqQ     <- mkFIFOF;
    FIFOF#(CacheLineResp#(lineSize)) l2RespQ    <- mkFIFOF;

    // Writeback buffer. A dirty victim is parked here and the fill is issued
    // immediately, instead of the fill waiting behind the victim's write
    // acknowledgement -- which cost a dirty miss two serialized L2 round trips
    // (S_EVICT_BRAM -> S_EVICT_SEND -> S_EVICT_ACK -> S_FILL_REQ).
    //
    // This is only safe because CacheTxnId now distinguishes a write ack from a
    // returning line; with responses matched by arrival order the two could not
    // be told apart. Parking the victim while the fill proceeds is what every
    // real cache does: the data is already out of the array, so nothing depends
    // on when it reaches the next level.
    FIFOF#(CacheLineReq#(lineSize)) wbQ <- mkSizedFIFOF(2);

    // ------------------------------------------------------------------
    // In-order completion buffer
    // ------------------------------------------------------------------
    // CachePMU requires the read Server to respond in order -- that is what
    // lets its rd_meta be a plain FIFO rather than the PMU's saved-cursor
    // registers (CachePMU.bsv:57). A blocking cache satisfies that for free by
    // serving one request at a time. Once misses stop occupying the unit a hit
    // can finish before an earlier miss, so the order has to be restored.
    //
    // Slots are allocated when a request is accepted, filled whenever their
    // data arrives, and drained strictly from the head: out of order inside,
    // in order at the interface, which is an ordinary in-order-retire
    // non-blocking cache.
    //
    // The waiting-target list lives here rather than inside each MSHR. A slot
    // records the fill it waits on and the tile of that line it wants, so a
    // returning line satisfies every slot pointing at it -- secondary-hit
    // merging with no separate target storage.
    //
    // State updates are collected on wires and applied by ONE rule. Several
    // rules need to touch different slots in the same cycle, and with dynamic
    // indices BSC cannot prove those slots differ: per-slot registers conflict
    // (G0004) and CRegs then trade that for a self-dependency through the index
    // mux (G0033). A single writer sidesteps both.
    Reg#(Bit#(CB_DEPTH)) cb_valid <- mkReg(0);
    Reg#(Bit#(CB_DEPTH)) cb_done  <- mkReg(0);
    Vector#(CB_DEPTH, Reg#(CacheTile)) cb_data <- replicateM(mkReg(defaultCacheTile()));
    Vector#(CB_DEPTH, Reg#(Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING)))))
        cb_mshr <- replicateM(mkReg(tagged Invalid));
    Vector#(CB_DEPTH, Reg#(Bit#(offsetBits))) cb_off <- replicateM(mkReg(0));
    Reg#(UInt#(TLog#(CB_DEPTH))) cb_head <- mkReg(0);
    Reg#(UInt#(TLog#(CB_DEPTH))) cb_tail <- mkReg(0);
    Reg#(UInt#(TLog#(CB_DEPTH))) pendingSlot <- mkReg(0);

    PulseWire pw_cb_alloc  <- mkPulseWire;
    PulseWire pw_cb_done   <- mkPulseWire;
    PulseWire pw_cb_retire <- mkPulseWire;
    Wire#(UInt#(TLog#(CB_DEPTH))) w_cb_done_slot <- mkDWire(0);
    Wire#(CacheTile)              w_cb_done_data <- mkDWire(defaultCacheTile());
    // The allocated and retired slots ride wires too, rather than cbApply
    // re-reading cb_tail and cb_head. Reading those pointers would make cbApply
    // need to run BEFORE the rule that advances them, while the pulses make it
    // run after -- a genuine cycle, which BSC resolves by making the rules
    // mutually exclusive. cbApply is unguarded and wins, so doReadReq would
    // never fire at all: reads simply stopped being serviced while writes
    // carried on, which reads as a hang rather than as a scheduling problem.
    Wire#(UInt#(TLog#(CB_DEPTH))) w_cb_alloc_slot  <- mkDWire(0);
    Wire#(UInt#(TLog#(CB_DEPTH))) w_cb_retire_slot <- mkDWire(0);
    // What the newly allocated slot is waiting for: Invalid for a hit, whose
    // data arrives a cycle later through pw_cb_done, or the MSHR whose fill
    // will carry it.
    Wire#(Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING)))) w_cb_alloc_mshr <- mkDWire(tagged Invalid);
    Wire#(Bit#(offsetBits)) w_cb_alloc_off <- mkDWire(0);

    // A fill satisfies every slot waiting on it, so it cannot use the
    // one-slot pw_cb_done path. It is a second event on the same single
    // writer, carrying the MERGED line -- a read that follows a write to the
    // same line has to see the written tile.
    PulseWire pw_cb_fill <- mkPulseWire;
    Wire#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) w_fill_mshr <- mkDWire(0);
    Wire#(Vector#(lineSize, CacheTile)) w_fill_line <- mkDWire(replicate(defaultCacheTile()));

    function Bool cbFull() = (cb_valid[cb_tail] == 1);

    // Allocate the next slot in request order. Ordering is fixed here, at
    // accept time, which is why it survives however out of order fills land.
    function Action cbAllocate(Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) waits_on,
                               Bit#(offsetBits) off);
        return action
            pw_cb_alloc.send();
            w_cb_alloc_slot <= cb_tail;
            w_cb_alloc_mshr <= waits_on;
            w_cb_alloc_off  <= off;
            pendingSlot <= cb_tail;
            cb_tail <= (cb_tail == fromInteger(valueOf(CB_DEPTH) - 1)) ? 0 : cb_tail + 1;
        endaction;
    endfunction

    // Mark a slot's data available.
    function Action cbComplete(UInt#(TLog#(CB_DEPTH)) slot, CacheTile t);
        return action
            pw_cb_done.send();
            w_cb_done_slot <= slot;
            w_cb_done_data <= t;
        endaction;
    endfunction

    rule cbApply;
        Bit#(CB_DEPTH) v = cb_valid;
        Bit#(CB_DEPTH) d = cb_done;
        // The per-slot vectors are rebuilt whole and written once. A dynamic
        // index and a static one writing the same Reg in one rule otherwise
        // leaves bsc to pick a priority between them, and the fill sweep and
        // the single-slot hit path would be exactly that.
        Vector#(CB_DEPTH, CacheTile) nd = readVReg(cb_data);
        Vector#(CB_DEPTH, Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING)))) nm = readVReg(cb_mshr);
        Vector#(CB_DEPTH, Bit#(offsetBits)) no = readVReg(cb_off);

        if (pw_cb_retire) begin
            v[w_cb_retire_slot] = 0;
            d[w_cb_retire_slot] = 0;
        end
        // Every slot pointing at the returning MSHR is satisfied at once:
        // secondary-hit merging, with the waiting-target list living here
        // rather than as separate storage inside each MSHR.
        if (pw_cb_fill)
            for (Integer sl = 0; sl < valueOf(CB_DEPTH); sl = sl + 1)
                if (v[sl] == 1 &&& nm[sl] matches tagged Valid .mm
                              &&& mm == w_fill_mshr) begin
                    d[sl] = 1;
                    nd[sl] = w_fill_line[no[sl]];
                    nm[sl] = tagged Invalid;
                end
        if (pw_cb_done) begin
            d[w_cb_done_slot] = 1;
            nd[w_cb_done_slot] = w_cb_done_data;
        end
        if (pw_cb_alloc) begin
            v[w_cb_alloc_slot] = 1;
            d[w_cb_alloc_slot] = 0;
            nm[w_cb_alloc_slot] = w_cb_alloc_mshr;
            no[w_cb_alloc_slot] = w_cb_alloc_off;
        end
        cb_valid <= v;
        cb_done  <= d;
        writeVReg(cb_data, nd);
        writeVReg(cb_mshr, nm);
        writeVReg(cb_off,  no);
    endrule

    // Retire in order. An allocated but unfinished slot holds the head, which
    // is what preserves the interface's ordering guarantee.
    rule cbRetire (cb_valid[cb_head] == 1 && cb_done[cb_head] == 1 && readRespQ.notFull);
        readRespQ.enq(cb_data[cb_head]);
        pw_cb_retire.send();
        w_cb_retire_slot <= cb_head;
        cb_head <= (cb_head == fromInteger(valueOf(CB_DEPTH) - 1)) ? 0 : cb_head + 1;
    endrule

    // ------------------------------------------------------------------
    // MSHR file
    // ------------------------------------------------------------------
    // docs/cache/MSHR_DESIGN.md carries the argument; the two rules it turns
    // on are:
    //
    //   a READ  matching an outstanding line becomes a target of its fill
    //   a WRITE matching an outstanding line STALLS
    //
    // The asymmetry is the whole design. Merging a write onto a line that an
    // earlier read is already waiting for would let that read observe a value
    // it precedes in program order, and nothing downstream could tell.
    //
    // Same single-writer discipline as the completion buffer, for the same
    // reason: allocate, mark-sent and free can all land in one cycle on
    // different slots, and with dynamic indices BSC cannot prove the slots
    // differ. Per-slot registers conflict (G0004) and CRegs then trade that
    // for a self-dependency through the index mux (G0033).
    Reg#(Bit#(CACHE_MAX_OUTSTANDING)) m_valid <- mkReg(0);
    Reg#(Bit#(CACHE_MAX_OUTSTANDING)) m_sent  <- mkReg(0);
`ifdef CACHE_NO_FETCH_WA
    // A no-fetch MSHR never goes to L2: it exists only to carry the write to
    // the install rule, and lives about one cycle. A completion MSHR does the
    // opposite -- it fetches a line that is already resident, to fill in the
    // tiles a no-fetch allocation left invalid.
    Reg#(Bit#(CACHE_MAX_OUTSTANDING)) m_nofetch  <- mkReg(0);
    Reg#(Bit#(CACHE_MAX_OUTSTANDING)) m_complete <- mkReg(0);
`endif
    Vector#(CACHE_MAX_OUTSTANDING, Reg#(Bit#(tagBits)))        m_tag  <- replicateM(mkReg(0));
    Vector#(CACHE_MAX_OUTSTANDING, Reg#(Bit#(TLog#(numSets)))) m_set  <- replicateM(mkReg(0));
    Vector#(CACHE_MAX_OUTSTANDING, Reg#(UInt#(TLog#(numWays)))) m_way <- replicateM(mkReg(0));
    // One pending write tile, not a line's worth. A write-allocate miss has
    // exactly one tile to place, and the ordering rules above forbid the case
    // a full per-MSHR merge buffer would exist to serve.
    Vector#(CACHE_MAX_OUTSTANDING, Reg#(Bool))            m_wr    <- replicateM(mkReg(False));
    Vector#(CACHE_MAX_OUTSTANDING, Reg#(Bit#(offsetBits))) m_woff <- replicateM(mkReg(0));
    Vector#(CACHE_MAX_OUTSTANDING, Reg#(CacheTile))       m_wtile <- replicateM(mkReg(defaultCacheTile()));
    // Primary and secondary read deallocations are accumulated locally.
    // The fill request carries the hints known at issue time; hints arriving
    // later still apply to the installed L1 line.
    Vector#(CACHE_MAX_OUTSTANDING, Reg#(Bit#(lineSize)))  m_dead  <- replicateM(mkReg(0));

    PulseWire pw_m_alloc <- mkPulseWire;
    Wire#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) w_m_alloc_slot <- mkDWire(0);
    Wire#(Bit#(tagBits))          w_m_alloc_tag   <- mkDWire(0);
    Wire#(Bit#(TLog#(numSets)))   w_m_alloc_set   <- mkDWire(0);
    Wire#(UInt#(TLog#(numWays)))  w_m_alloc_way   <- mkDWire(0);
    Wire#(Bool)                   w_m_alloc_wr    <- mkDWire(False);
    Wire#(Bit#(offsetBits))       w_m_alloc_woff  <- mkDWire(0);
    Wire#(CacheTile)              w_m_alloc_wtile <- mkDWire(defaultCacheTile());
    Wire#(Bit#(lineSize))         w_m_alloc_dead  <- mkDWire(0);
`ifdef CACHE_NO_FETCH_WA
    Wire#(Bool)                   w_m_alloc_nofetch  <- mkDWire(False);
    Wire#(Bool)                   w_m_alloc_complete <- mkDWire(False);
`endif

    PulseWire pw_m_sent <- mkPulseWire;
    Wire#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) w_m_sent_slot <- mkDWire(0);
    PulseWire pw_m_free <- mkPulseWire;
    Wire#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) w_m_free_slot <- mkDWire(0);

    PulseWire pw_m_dead <- mkPulseWire;
    Wire#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) w_m_dead_slot <- mkDWire(0);
    Wire#(Bit#(offsetBits)) w_m_dead_off <- mkDWire(0);

    rule mshrApply;
        Bit#(CACHE_MAX_OUTSTANDING) v = m_valid;
        Bit#(CACHE_MAX_OUTSTANDING) sn = m_sent;
        if (pw_m_free) begin v[w_m_free_slot] = 0; sn[w_m_free_slot] = 0; end
        if (pw_m_sent) sn[w_m_sent_slot] = 1;
        if (pw_m_alloc) begin
            v[w_m_alloc_slot] = 1;
            sn[w_m_alloc_slot] = 0;
            m_tag[w_m_alloc_slot]   <= w_m_alloc_tag;
            m_set[w_m_alloc_slot]   <= w_m_alloc_set;
            m_way[w_m_alloc_slot]   <= w_m_alloc_way;
            m_wr[w_m_alloc_slot]    <= w_m_alloc_wr;
            m_woff[w_m_alloc_slot]  <= w_m_alloc_woff;
            m_wtile[w_m_alloc_slot] <= w_m_alloc_wtile;
        end
`ifdef CACHE_NO_FETCH_WA
        Bit#(CACHE_MAX_OUTSTANDING) nf = m_nofetch;
        Bit#(CACHE_MAX_OUTSTANDING) cp = m_complete;
        if (pw_m_free) begin nf[w_m_free_slot] = 0; cp[w_m_free_slot] = 0; end
        if (pw_m_alloc) begin
            nf[w_m_alloc_slot] = pack(w_m_alloc_nofetch);
            cp[w_m_alloc_slot] = pack(w_m_alloc_complete);
        end
        m_nofetch  <= nf;
        m_complete <= cp;
`endif
        for (Integer j=0; j<valueOf(CACHE_MAX_OUTSTANDING); j=j+1) begin
            Bit#(lineSize) dead = m_dead[j];
            if (pw_m_dead && w_m_dead_slot == fromInteger(j)) dead[w_m_dead_off] = 1;
            if (pw_m_alloc && w_m_alloc_slot == fromInteger(j)) dead = w_m_alloc_dead;
            m_dead[j] <= dead;
        end
        m_valid <= v;
        m_sent  <= sn;
    endrule

    // Any outstanding MSHR for this line. Used to BLOCK: nothing may allocate
    // a second slot for a line that already has one.
    function Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING)))
            mshrMatchAny(Bit#(TLog#(numSets)) si, Bit#(tagBits) t);
        Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) r = tagged Invalid;
        for (Integer i = 0; i < valueOf(CACHE_MAX_OUTSTANDING); i = i + 1)
            if (!isValid(r) && m_valid[i] == 1 && m_set[i] == si && m_tag[i] == t)
                r = tagged Valid fromInteger(i);
        return r;
    endfunction

    // Is this line already being FETCHED? Reads merge onto it, writes wait.
    // A no-fetch slot is excluded on purpose: there is no line coming back to
    // merge onto, and it carries one tile rather than the whole line, so a
    // reader that attached to it would be handed seven tiles of nothing. Such
    // a reader waits for the install instead -- about a cycle -- and then
    // either hits or takes the sector-miss path below.
    function Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING)))
            mshrMatch(Bit#(TLog#(numSets)) si, Bit#(tagBits) t);
        Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) r = tagged Invalid;
        for (Integer i = 0; i < valueOf(CACHE_MAX_OUTSTANDING); i = i + 1)
            if (!isValid(r) && m_valid[i] == 1 && m_set[i] == si && m_tag[i] == t
`ifdef CACHE_NO_FETCH_WA
                    && m_nofetch[i] == 0
`endif
                                                                                 )
                r = tagged Valid fromInteger(i);
        return r;
    endfunction

    function Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) mshrFree();
        Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) r = tagged Invalid;
        for (Integer i = 0; i < valueOf(CACHE_MAX_OUTSTANDING); i = i + 1)
            if (!isValid(r) && m_valid[i] == 0)
                r = tagged Valid fromInteger(i);
        return r;
    endfunction

    function Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) mshrToSend();
        Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) r = tagged Invalid;
        for (Integer i = 0; i < valueOf(CACHE_MAX_OUTSTANDING); i = i + 1)
            if (!isValid(r) && m_valid[i] == 1 && m_sent[i] == 0
`ifdef CACHE_NO_FETCH_WA
                    && m_nofetch[i] == 0
`endif
                                                                  )
                r = tagged Valid fromInteger(i);
        return r;
    endfunction

    // Ways an outstanding fill has already claimed in this set.
    //
    // Needed because allocation invalidates the victim's tag immediately, so a
    // later lookup misses on a line that is about to be overwritten instead of
    // hitting stale data. That also makes the way look free, and without this
    // mask a second miss in the same set would be handed the same way and two
    // fills would race for one line of storage.
    function Bit#(numWays) reservedWays(Bit#(TLog#(numSets)) si);
        Bit#(numWays) r = 0;
        for (Integer i = 0; i < valueOf(CACHE_MAX_OUTSTANDING); i = i + 1)
            if (m_valid[i] == 1 && m_set[i] == si)
                r[m_way[i]] = 1'b1;
        return r;
    endfunction

    function Action allocMshr(UInt#(TLog#(CACHE_MAX_OUTSTANDING)) slot,
                              Bit#(tagBits) t, Bit#(TLog#(numSets)) si,
                              UInt#(TLog#(numWays)) way, Bool is_wr,
                              Bit#(offsetBits) woff, CacheTile wtile,
                              Bit#(lineSize) hint, Bool nofetch, Bool complete);
        return action
            pw_m_alloc.send();
`ifdef CACHE_NO_FETCH_WA
            w_m_alloc_nofetch  <= nofetch;
            w_m_alloc_complete <= complete;
`endif
            w_m_alloc_slot  <= slot;
            w_m_alloc_tag   <= t;
            w_m_alloc_set   <= si;
            w_m_alloc_way   <= way;
            w_m_alloc_wr    <= is_wr;
            w_m_alloc_woff  <= woff;
            w_m_alloc_wtile <= wtile;
            w_m_alloc_dead  <= hint;
        endaction;
    endfunction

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

    Reg#(UInt#(32)) writebacksOutstanding <- mkReg(0);
    PulseWire wbSent <- mkPulseWire;
    PulseWire wbAck <- mkPulseWire;
    rule countWritebacks;
        if (wbSent != wbAck)
            writebacksOutstanding <= wbSent ? writebacksOutstanding + 1
                                           : writebacksOutstanding - 1;
    endrule


    // Performance counters
    Reg#(UInt#(32)) ctr_read_hits    <- mkReg(0);
    Reg#(UInt#(32)) ctr_read_misses  <- mkReg(0);
    Reg#(UInt#(32)) ctr_write_hits   <- mkReg(0);
    Reg#(UInt#(32)) ctr_write_misses <- mkReg(0);
`ifdef CACHE_NO_FETCH_WA
    Reg#(UInt#(32)) ctr_nofetch_allocs   <- mkReg(0);
    Reg#(UInt#(32)) ctr_sector_misses    <- mkReg(0);
`endif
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
    // Reads that merged onto a fill already in flight instead of issuing a
    // second request for the same line. Counted as misses too: the data was
    // not in the array.
    Reg#(UInt#(32)) ctr_secondary_hits <- mkReg(0);
    Reg#(UInt#(TAdd#(TLog#(numSets), 1))) flushSet <- mkReg(0);

    // Running counters (replace iterative countValidLines/countDirtyLines)
    Reg#(UInt#(32)) ctr_cur_valid_lines <- mkReg(0);
    Reg#(UInt#(32)) ctr_cur_dirty_lines <- mkReg(0);

    // Saved state from tag lookups — avoids extra RegFile reads in later states
    Reg#(Bit#(tagBits)) savedVictimTagBits <- mkRegU;
    Reg#(Bool)          savedVictimWasValid <- mkReg(False);
    // The victim's METADATA, snapshotted with its tag rather than re-read at
    // writeback time.
    //
    // allocMiss invalidates the victim's tag and then hands the same way to
    // the new MSHR, so from that moment the way's dead map and valid map
    // belong to whichever line lands there next -- and the eviction is still
    // one or more cycles from reading them. With no-fetch write allocation
    // that next line arrives immediately: installNoFetch can fire the cycle
    // after allocMiss, so doEvictBram was reading the NEW line's maps while
    // writing the OLD line's data. It surfaced as the partial-writeback
    // fail-stop firing 1,496 times with dealloc off, and with dealloc on it
    // would instead have skipped writebacks it should have performed,
    // silently, because the incoming line's map reads as all-dead. Harmless
    // in this workload, where the outgoing line really is dead, and wrong in
    // general. Snapshotting is the fix; completeFill can race the same way,
    // so this is not specific to no-fetch.
    Reg#(Bit#(lineSize)) savedVictimDead <- mkReg(0);
`ifdef CACHE_NO_FETCH_WA
    Reg#(Bit#(lineSize)) savedVictimValid <- mkReg(0);
`endif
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
        return truncate(upper % zeroExtend(pack(rg_active_sets)));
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

    // Invalid way first, else the highest LRU counter -- but only among ways no
    // outstanding fill has reserved. Invalid means "nothing to evict", so it is
    // still preferred over an LRU victim.
    //
    // Returns Invalid when every way in the set is reserved, which is a
    // structural stall rather than an error: the request waits in its queue
    // until a fill retires.
    function Maybe#(UInt#(TLog#(numWays))) findVictim(Bit#(TLog#(numSets)) si);
        Bit#(numWays) res = reservedWays(si);
        Maybe#(UInt#(TLog#(numWays))) inv = tagged Invalid;
        Maybe#(UInt#(TLog#(numWays))) lru = tagged Invalid;
        UInt#(TLog#(numWays)) maxL = 0;
        for (Integer w = 0; w < iNumWays; w = w + 1)
            // Partial dirty lines are evictable: writeMask preserves the
            // backing tiles this L1 never received.
            if (res[w] == 0) begin
                if (!isValid(inv) && !tagArray[w].sub(si).valid)
                    inv = tagged Valid fromInteger(w);
                if (!isValid(lru) || lruCounters[w].sub(si) >= maxL) begin
                    maxL = lruCounters[w].sub(si);
                    lru  = tagged Valid fromInteger(w);
                end
            end
        return isValid(inv) ? inv : lru;
    endfunction

    function Action touchLRU(Bit#(TLog#(numSets)) si, UInt#(TLog#(numWays)) way);
        action
            let oldRank = lruCounters[pack(way)].sub(si);
            for (Integer w = 0; w < iNumWays; w = w + 1) begin
                let rank = lruCounters[w].sub(si);
                lruCounters[w].upd(si, (fromInteger(w) == way) ? 0
                                      : (rank < oldRank ? rank + 1 : rank));
            end
        endaction
    endfunction

    // ============================================================
    // Initialization — one set per cycle
    // ============================================================

    Bit#(lineSize) dtZero = 0;
    Bit#(lineSize) dtAllDead = ~dtZero;

    // A line whose every tile is dead has no live data left, so its writeback is
    // dropped. Without hints every dirty line is written back, giving the
    // plain-writeback baseline the dealloc variant is measured against.
    function Bool lineIsAllDead(Bit#(lineSize) mask);
        return rg_hints && mask == dtAllDead;
    endfunction

    rule l1Init if (!l1_initialized);
        for (Integer w = 0; w < iNumWays; w = w + 1) begin
            tagArray[w].upd(l1_initIdx, TagEntry { valid: False, dirty: False, tag: 0 });
            lruCounters[w].upd(l1_initIdx, fromInteger(w));
            wasReadSinceInstall[w].upd(l1_initIdx, False);
            deadTiles[w].upd(l1_initIdx, dtAllDead);
`ifdef CACHE_NO_FETCH_WA
            validTiles[w].upd(l1_initIdx, 0);
`endif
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
        busyReg <= !l1_initialized || state != S_READY || flushReq
            || readReqQ.notEmpty || writeReqQ.notEmpty || m_valid != 0
            || wbQ.notEmpty || l2ReqQ.notEmpty || l2RespQ.notEmpty
            || writebacksOutstanding != 0 || cb_valid != 0;
    endrule

    // ============================================================
    // Rules — normal request handling
    // ============================================================

    // ---- the accept decision, shared by all three accept sites ----
    //
    // Three sites exist because a hit returns its data one cycle after it is
    // accepted, and the rule that returns it also accepts the next request so
    // back-to-back hits pipeline. The decision itself lives here once.

    function Bool canAcceptRead(VirtualAddr a);
        let si = addrSet(a);
        let t  = addrTag(a);
        let hw = findWay(si, t);
`ifdef CACHE_NO_FETCH_WA
        // Resident is not enough once lines can be partly valid: the tile
        // itself has to be there. If it is not, this is a sector miss and
        // needs a free slot and the (single) completion buffer.
        Bool tileHere = False;
        if (hw matches tagged Valid .w)
            tileHere = (validTiles[pack(w)].sub(si))[addrOff(a)] == 1;
        return (isValid(hw) && tileHere)
            || (isValid(hw) && !tileHere && isValid(mshrMatch(si, t)))
            || (isValid(hw) && !tileHere && !completionBusy && isValid(mshrFree()))
            || (!isValid(hw) && isValid(mshrMatch(si, t)))
            || (!isValid(hw) && !isValid(mshrMatchAny(si, t))
                && isValid(mshrFree()) && isValid(findVictim(si)));
`else
        return isValid(hw)                                    // resident
            || isValid(mshrMatch(si, t))                      // merges onto a fill
            || (isValid(mshrFree()) && isValid(findVictim(si)));
`endif
    endfunction

    function Bool canAcceptWrite(VirtualAddr a);
        let si = addrSet(a);
        let t  = addrTag(a);
        // A write must NOT merge onto a line already being fetched. A read
        // that is already a target of that fill precedes this write, and
        // merging would hand it a value from the future -- so an outstanding
        // line is the one case a write is turned away even though the address
        // is "known".
        return !isValid(mshrMatchAny(si, t))
            && (isValid(findWay(si, t))
                || (isValid(mshrFree()) && isValid(findVictim(si))));
    endfunction

    // A read that joins a fill already in flight. No request goes to L2, and
    // cbApply's fill sweep will hand it its tile out of the returning line.
    function Action secondaryRead(UInt#(TLog#(CACHE_MAX_OUTSTANDING)) m,
                                  VirtualAddr a, Bool markDead);
        return action
            cbAllocate(tagged Valid m, addrOff(a));
            if (markDead) begin
                pw_m_dead.send(); w_m_dead_slot <= m; w_m_dead_off <= addrOff(a);
            end
            ctr_read_misses    <= ctr_read_misses + 1;
            ctr_secondary_hits <= ctr_secondary_hits + 1;
        endaction;
    endfunction

    // No-fetch write allocation. A write miss installs the line from the
    // store alone and never reads the old contents from L2, because the old
    // contents are about to be overwritten. Standard policy -- Jouppi calls
    // it write-validate -- and the reason it needs per-tile valid bits is
    // that a write miss covers one tile, not the line.
    //
    // It is worth being exact about why this is not just "the PMU again".
    // The cache still tags, still associates, still evicts by LRU and still
    // fetches: a read of a tile this line never received goes to L2 like any
    // other miss. What it stops doing is fetching data it can prove it is
    // about to discard.
`ifdef CACHE_NO_FETCH_WA
    Bool noFetchWA = True;
`else
    Bool noFetchWA = False;
`endif

    // The primary-miss path. Reserves a way, invalidates the victim, and
    // either parks a dirty victim -- one cycle in S_EVICT_BRAM, where port A
    // of the array is busy reading it out -- or goes straight back to S_READY
    // ready to accept another request. Nothing here waits for L2.
    function Action allocMiss(UInt#(TLog#(CACHE_MAX_OUTSTANDING)) slot,
                              VirtualAddr a, Bool is_wr, CacheTile wdata,
                              Bool markDead, Bool nofetch);
        return action
            let si     = addrSet(a);
            let t      = addrTag(a);
            let victim = fromMaybe(0, findVictim(si));
            let ve     = tagArray[pack(victim)].sub(si);
            Bit#(lineSize) hint = 0;
            if (markDead) hint[addrOff(a)] = 1'b1;
            allocMshr(slot, t, si, victim, is_wr, addrOff(a), wdata, hint,
                      nofetch, False);
            // Invalidated now rather than when the line lands, so a lookup in
            // between misses instead of hitting a line about to be
            // overwritten. reservedWays is what stops the way being handed out
            // twice while it looks free.
            tagArray[pack(victim)].upd(si, TagEntry { valid: False, dirty: False, tag: 0 });
            savedVictimTagBits  <= ve.tag;
            savedVictimWasValid <= ve.valid;
            savedVictimDead     <= deadTiles[pack(victim)].sub(si);
`ifdef CACHE_NO_FETCH_WA
            savedVictimValid    <= validTiles[pack(victim)].sub(si);
`endif
            activeWay           <= victim;

            if (!ve.valid) begin
                if (is_wr) ctr_cold_write_misses <= ctr_cold_write_misses + 1;
                else       ctr_cold_read_misses  <= ctr_cold_read_misses + 1;
            end else begin
                ctr_cur_valid_lines <= ctr_cur_valid_lines - 1;
                if (ctr_cur_valid_lines < rg_active_sets * fromInteger(iNumWays))
                    ctr_conflict_evictions <= ctr_conflict_evictions + 1;
                if (wasReadSinceInstall[pack(victim)].sub(si))
                    ctr_useful_evictions <= ctr_useful_evictions + 1;
                else
                    ctr_dead_evictions <= ctr_dead_evictions + 1;
            end

            if (ve.valid && ve.dirty) begin
                ctr_cur_dirty_lines <= ctr_cur_dirty_lines - 1;
                dataBrams[victim].a.put(False, si, ?);
                state <= S_EVICT_BRAM;
            end else begin
                if (ve.valid) ctr_clean_evictions <= ctr_clean_evictions + 1;
                state <= S_READY;
            end
        endaction;
    endfunction

    // Accept a read: resident, merges onto a fill, or allocates one.
    function Action takeRead(L1ReadReq req);
        return action
            let si = addrSet(req.addr);
            let t  = addrTag(req.addr);
            let hw = findWay(si, t);
            pendingAddr     <= req.addr;
            pendingIsWrite  <= False;
            pendingMarkDead <= req.markDead;
            if (hw matches tagged Valid .w
`ifdef CACHE_NO_FETCH_WA
                &&& (validTiles[pack(w)].sub(si))[addrOff(req.addr)] == 1
`endif
                                                                        ) begin
                cbAllocate(tagged Invalid, addrOff(req.addr));
                dataBrams[w].a.put(False, si, ?);
                activeWay <= w;
                touchLRU(si, w);
                state <= S_READ_HIT_BRAM;
                ctr_read_hits <= ctr_read_hits + 1;
                wasReadSinceInstall[pack(w)].upd(si, True);
            end
`ifdef CACHE_NO_FETCH_WA
            // Sector miss: the line is here but this tile never arrived,
            // because a no-fetch allocation only installs what was written.
            // The line stays where it is and keeps its way; a fetch is issued
            // purely to fill in the tiles it is missing, and completeFill
            // merges the fetched line UNDER the tiles already present. This
            // is the path that keeps write-validate a cache: the data is
            // still in memory and is still gone and got when it is needed.
            else if (isValid(hw) &&& mshrMatch(si, t) matches tagged Valid .m) begin
                secondaryRead(m, req.addr, req.markDead);
                state <= S_READY;
            end
            else if (hw matches tagged Valid .w) begin
                let slot = fromMaybe(0, mshrFree());
                cbAllocate(tagged Valid slot, addrOff(req.addr));
                dataBrams[w].a.put(False, si, ?);
                activeWay       <= w;
                completionBusy  <= True;
                completionSlot  <= slot;
                completionValid <= validTiles[pack(w)].sub(si);
                completionDirty <= tagArray[pack(w)].sub(si).dirty;
                Bit#(lineSize) hint = 0;
                if (req.markDead) hint[addrOff(req.addr)] = 1;
                allocMshr(slot, t, si, w, False, addrOff(req.addr),
                          defaultCacheTile(), hint, False, True);
                ctr_read_misses   <= ctr_read_misses + 1;
                ctr_sector_misses <= ctr_sector_misses + 1;
                state <= S_COMPLETE_BRAM;
            end
`endif
            else if (mshrMatch(si, t) matches tagged Valid .m) begin
                secondaryRead(m, req.addr, req.markDead);
                state <= S_READY;
            end else begin
                let slot = fromMaybe(0, mshrFree());
                // The primary registers itself as a target exactly like a
                // secondary one. There is no separate "the request that caused
                // the fill" path, which is the point of putting the target list
                // in the completion buffer.
                cbAllocate(tagged Valid slot, addrOff(req.addr));
                ctr_read_misses <= ctr_read_misses + 1;
                allocMiss(slot, req.addr, False, defaultCacheTile(), req.markDead, False);
            end
        endaction;
    endfunction

    // Accept a write. No completion-buffer slot: writes have no response.
    function Action takeWrite(L1WriteReq req);
        return action
            let si = addrSet(req.addr);
            let t  = addrTag(req.addr);
            let hw = findWay(si, t);
            pendingAddr     <= req.addr;
            pendingWData    <= req.data;
            pendingIsWrite  <= True;
            pendingMarkDead <= False;
            if (hw matches tagged Valid .w) begin
                dataBrams[w].a.put(False, si, ?);
                activeWay <= w;
                touchLRU(si, w);
                savedHitDirty <= tagArray[w].sub(si).dirty;
                state <= S_WRITE_HIT_BRAM;
                ctr_write_hits <= ctr_write_hits + 1;
            end else begin
                ctr_write_misses <= ctr_write_misses + 1;
                allocMiss(fromMaybe(0, mshrFree()), req.addr, True, req.data, False,
                          noFetchWA);
            end
        endaction;
    endfunction

    // ---- accept from S_READY ----

    rule doReadReq (state == S_READY && l1_initialized && readReqQ.notEmpty
                    && !cbFull()
                    // Reads wait for the write queue to drain. The two queues
                    // carried no address comparison between them, so a read
                    // could be serviced ahead of a queued write to the same
                    // line and return the pre-write contents -- for a line not
                    // yet resident, that is L2's uninitialised data. writeFwd
                    // only forwards between consecutive writes, so it does not
                    // cover this.
                    //
                    // The MSHR ordering rules protect a read that is already a
                    // target of a fill, but not one arriving while a write to
                    // the same line still sits unaccepted in writeReqQ -- a
                    // FIFOF cannot be asked about its contents. Closing that
                    // needs a store queue with an address CAM and
                    // store-to-load forwarding; see docs/cache/MSHR_DESIGN.md.
                    && !writeReqQ.notEmpty
                    && canAcceptRead(readReqQ.first.addr));
        let req = readReqQ.first; readReqQ.deq;
        rg_prefer_read <= False;
        takeRead(req);
    endrule

    // Writes have absolute priority, the other half of the strict ordering in
    // doReadReq. Keeping an alternation here deadlocked: a read waits for the
    // write queue to drain, while rg_prefer_read -- set True by the previous
    // write -- made this rule wait for the read queue to drain. Each side then
    // held the other, the unit went idle at 0% utilisation, and the symptom was
    // a shuffle timeout with no outputs rather than anything that looked like a
    // cache problem.
    rule doWriteReq (state == S_READY && l1_initialized && writeReqQ.notEmpty
                     && canAcceptWrite(writeReqQ.first.addr));
        let req = writeReqQ.first; writeReqQ.deq;
        rg_prefer_read <= True;
        writeFwd       <= False;
        takeWrite(req);
    endrule

`ifdef CACHE_NO_FETCH_WA
    rule doCompleteBram (state == S_COMPLETE_BRAM);
        completionLine <= dataBrams[activeWay].a.read();
        state <= S_READY;
    endrule
`endif

    // ---- Read hit: BRAM data ready, return tile AND pipeline next request ----
    rule doReadHitBram (state == S_READ_HIT_BRAM);
        let lineData = dataBrams[activeWay].a.read();
        let off = addrOff(pendingAddr);
        cbComplete(pendingSlot, lineData[off]);

        // A read that carried a dealloc marks its tile dead, which is what lets
        // doEvictBram drop the writeback later. Without hints the marker is
        // ignored so the cache behaves like a plain writeback cache.
        if (rg_hints && pendingMarkDead) begin
            let dSi = addrSet(pendingAddr);
            Bit#(lineSize) curDead = deadTiles[pack(activeWay)].sub(dSi);
            curDead[off] = 1'b1;
            deadTiles[pack(activeWay)].upd(dSi, curDead);
        end

        // Same write-first ordering as doReadReq. This path pipelines the next
        // read in the cycle the current one returns and dequeues readReqQ
        // directly, so without this condition it reopens exactly the
        // read-after-write hazard doReadReq's guard closes.
        if (readReqQ.notEmpty && !writeReqQ.notEmpty && !cbFull()
                && canAcceptRead(readReqQ.first.addr)) begin
            let req = readReqQ.first; readReqQ.deq;
            takeRead(req);
        end else if (writeReqQ.notEmpty && !readReqQ.notEmpty
                     && canAcceptWrite(writeReqQ.first.addr)) begin
            let req = writeReqQ.first; writeReqQ.deq;
            writeFwd <= False;
            takeWrite(req);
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

`ifdef CACHE_NO_FETCH_WA
        // A write to a resident line makes that tile present whether or not
        // it ever came from memory. This is how a no-fetch line fills up.
        Bit#(lineSize) curValid = validTiles[pack(activeWay)].sub(si);
        curValid[addrOff(pendingAddr)] = 1'b1;
        validTiles[pack(activeWay)].upd(si, curValid);
`endif
        Bit#(lineSize) curDead = deadTiles[pack(activeWay)].sub(si);
        curDead[off] = 1'b0;
        deadTiles[pack(activeWay)].upd(si, curDead);

        if (!savedHitDirty) ctr_cur_dirty_lines <= ctr_cur_dirty_lines + 1;
        tagArray[pack(activeWay)].upd(si, TagEntry {
            valid: True, dirty: True, tag: addrTag(pendingAddr)
        });

        // Same-line back-to-back writes forward through writeFwdLine: port A
        // returns stale data for an address port B is writing this cycle, so
        // the next write RMWs the line held here instead of re-reading it.
        //
        // Only a HIT may be chained here, unlike the read path. This rule has
        // already spent the tag store's single write port marking the current
        // line dirty, and allocMiss needs that same port to invalidate its
        // victim -- two `upd`s on one RegFile in one rule is G0004. A write
        // miss therefore drops to S_READY and is accepted by doWriteReq on the
        // next cycle. That one cycle is the price of invalidating victims at
        // allocation time, which is what reservedWays needs to stop a way
        // being handed to two fills at once.
        let nx  = writeReqQ.first;
        let nsi = addrSet(nx.addr);
        let nhw = findWay(nsi, addrTag(nx.addr));
        if (writeReqQ.notEmpty && !readReqQ.notEmpty && isValid(nhw)
                && canAcceptWrite(nx.addr)) begin
            writeReqQ.deq;
            let w2 = fromMaybe(0, nhw);

            pendingAddr     <= nx.addr;
            pendingWData    <= nx.data;
            pendingIsWrite  <= True;
            pendingMarkDead <= False;

            activeWay <= w2;
            touchLRU(nsi, w2);
            savedHitDirty <= tagArray[w2].sub(nsi).dirty;
            ctr_write_hits <= ctr_write_hits + 1;
            state <= S_WRITE_HIT_BRAM;
            if (w2 == activeWay && nsi == si) begin
                writeFwd     <= True;
                writeFwdLine <= lineData;
            end else begin
                dataBrams[w2].a.put(False, nsi, ?);
                writeFwd <= False;
            end
        end else begin
            writeFwd <= False;
            state <= S_READY;
        end
    endrule

    // ---- One cycle with port A busy reading a dirty victim out ----
    //
    // The tag was invalidated and the way reserved when the MSHR was
    // allocated, so nothing here touches the tag store; this is purely the
    // array read plus the handoff to the writeback buffer. No new request is
    // accepted meanwhile, which is why at most one eviction is ever in flight
    // and why the BRAM's port-A output is still the victim's line.
    rule doEvictBram (state == S_EVICT_BRAM);
        let evictLine = dataBrams[activeWay].a.read();
        let si = addrSet(pendingAddr);
        // Both maps come from the snapshot taken when this victim was chosen,
        // not from the array, which by now may describe its replacement.
        Bool skipWriteback = lineIsAllDead(savedVictimDead);
        ctr_evictions <= ctr_evictions + 1;

        if (!skipWriteback)
            wbQ.enq(CacheLineReq {
                reqType: CacheReq_Write,
                addr:    rebuildAddr(savedVictimTagBits),
                data:    evictLine,
                deadMask: savedVictimDead,
`ifdef CACHE_NO_FETCH_WA
                writeMask: savedVictimValid,
`else
                writeMask: ~0,
`endif
                // Tagged as a write so its acknowledgement can never be
                // mistaken for a returning line.
                txn: cacheTxn(True, 0)
            });
        else
            ctr_skipped_writebacks <= ctr_skipped_writebacks + 1;

        savedVictimWasValid <= False;
        state <= S_READY;
    endrule

    // Drain the writeback buffer into l2ReqQ. From l2ReqQ onward order is
    // preserved all the way to the L2 -- the queue is a FIFO, the seam moves
    // beats in order, and mkL2Subsystem holds one request per port outstanding
    // -- so this is the only place a writeback and a fill can be reordered.
    rule drainWriteback (wbQ.notEmpty);
        l2ReqQ.enq(wbQ.first);
        wbQ.deq;
        wbSent.send();
    endrule

    // A write acknowledgement carries no data and updates nothing, so it is
    // absorbed wherever it appears rather than in a dedicated state. Matching
    // on the tag is what makes this independent of arrival order: the ack may
    // overtake or trail the fill and either is fine.
    rule absorbWriteAck (state != S_FLUSH_SEND && l2RespQ.notEmpty && l2RespQ.first.txn.is_write);
        l2RespQ.deq;
        wbAck.send();
    endrule

    // ---- Issue the fill for the oldest MSHR that has not sent one ----
    //
    // The slot rides in the transaction tag, so fills may come back in any
    // order; nothing here or in completeFill depends on the order requests
    // were issued.
    // A fill may NOT overtake a parked writeback. If line X's dirty victim is
    // still sitting in wbQ when a miss on X is accepted, letting read(X) into
    // l2ReqQ first means the L2 answers from its stale copy -- and because a
    // CacheTile carries st/t_st, the stale line delivers stale STOP TOKENS,
    // which surfaces far away as two streams disagreeing at a BinaryMap rather
    // than as anything resembling a cache problem.
    //
    // The blocking L1 could not hit this: it accepted no new request while a
    // fill was outstanding, so wbQ had always drained before any second miss
    // could be issued. Accepting misses back to back is exactly what MSHRs
    // add, so the guard arrives with them.
    //
    // Waiting on wbQ costs a cycle or two and keeps the writeback buffer's
    // actual win, which is not waiting for the write ACK.
    rule issueFill (isValid(mshrToSend()) && !wbQ.notEmpty);
        let i = fromMaybe(0, mshrToSend());
        l2ReqQ.enq(CacheLineReq {
            reqType: CacheReq_Read,
            addr:    rebuildAddr(m_tag[i]),
            data:    replicate(defaultCacheTile()),
            deadMask: m_dead[i],
            writeMask: 0,
            txn:     cacheTxn(False, i)
        });
        pw_m_sent.send();
        w_m_sent_slot <= i;
    endrule

`ifdef CACHE_NO_FETCH_WA
    function Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) mshrNoFetchReady();
        Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) r = tagged Invalid;
        for (Integer i = 0; i < valueOf(CACHE_MAX_OUTSTANDING); i = i + 1)
            if (!isValid(r) && m_valid[i] == 1 && m_nofetch[i] == 1)
                r = tagged Valid fromInteger(i);
        return r;
    endfunction

    // Install a write-allocated line without ever asking L2 for it. This is
    // completeFill with the fetch removed: same install, same dead-tile
    // bookkeeping, but the line's contents are the store and nothing else,
    // and only that tile is marked valid.
    rule installNoFetch (isValid(mshrNoFetchReady()));
        let i  = fromMaybe(0, mshrNoFetchReady());
        let si = m_set[i];
        let t  = m_tag[i];
        let w  = m_way[i];

        Vector#(lineSize, CacheTile) lineData = replicate(defaultCacheTile());
        lineData[m_woff[i]] = m_wtile[i];
        dataBrams[w].b.put(True, si, lineData);

        Bit#(lineSize) v = 0;
        v[m_woff[i]] = 1'b1;
        validTiles[pack(w)].upd(si, v);

        Bit#(lineSize) newDead = dtAllDead;
        newDead[m_woff[i]] = 1'b0;
        deadTiles[pack(w)].upd(si, newDead);

        tagArray[pack(w)].upd(si, TagEntry { valid: True, dirty: True, tag: t });
        touchLRU(si, w);
        wasReadSinceInstall[pack(w)].upd(si, False);

        ctr_cur_valid_lines <= ctr_cur_valid_lines + 1;
        ctr_cur_dirty_lines <= ctr_cur_dirty_lines + 1;
        ctr_nofetch_allocs  <= ctr_nofetch_allocs + 1;
        if (ctr_cur_valid_lines + 1 > ctr_peak_valid_lines)
            ctr_peak_valid_lines <= ctr_cur_valid_lines + 1;

        pw_m_free.send();
        w_m_free_slot <= i;
    endrule
`endif

    // ---- A line comes back: install it and satisfy everyone waiting ----
    //
    // More urgent than the accept and hit rules because it shares the tag
    // store's write port with them, so a returning line costs one accept slot.
    // That is a real structural hazard, not a scheduling artefact, and it
    // cannot starve them: at most CACHE_MAX_OUTSTANDING fills can be in
    // flight, so the rule runs out of work.
    `ifdef CACHE_NO_FETCH_WA
    // installNoFetch installs a line too, through the same tag-store write
    // port, so it takes the same precedence over the accept and hit rules.
    (* descending_urgency = "completeFill, installNoFetch, doReadHitBram, doWriteHitBram, doReadReq, doWriteReq" *)
`else
    (* descending_urgency = "completeFill, doReadHitBram, doWriteHitBram, doReadReq, doWriteReq" *)
`endif

    rule completeFill (l2RespQ.notEmpty && !l2RespQ.first.txn.is_write);
        let resp = l2RespQ.first; l2RespQ.deq;
        let i  = resp.txn.slot;
        let si = m_set[i];
        let t  = m_tag[i];
        let w  = m_way[i];

        // Merge the pending write tile BEFORE anything reads the line: a read
        // that secondary-hit this MSHR follows that write in program order and
        // has to see it.
        Vector#(lineSize, CacheTile) lineData = resp.data;
        if (m_wr[i]) lineData[m_woff[i]] = m_wtile[i];
`ifdef CACHE_NO_FETCH_WA
        // A completion fetches a line that is already resident and partly
        // written. The tiles already present are NEWER than anything memory
        // can supply, so the fetched line goes underneath them, not over.
        Bool isCompletion = m_complete[i] == 1;
        if (isCompletion)
            for (Integer j = 0; j < iLineSize; j = j + 1)
                if (completionValid[j] == 1) lineData[j] = completionLine[j];
`endif

        dataBrams[w].b.put(True, si, lineData);

        // A freshly filled line is installed all-dead except for the tile just
        // written, so a clean fill is never written back.
        Bit#(lineSize) newDead = dtAllDead;
        if (m_wr[i]) newDead[m_woff[i]] = 1'b0;
`ifdef CACHE_NO_FETCH_WA
        // A completion must not reset the dead map: the line's own history of
        // deallocations still holds, and the tiles it already had are live.
        if (isCompletion) newDead = deadTiles[pack(w)].sub(si);
`endif
        if (rg_hints) newDead = newDead | m_dead[i];
        deadTiles[pack(w)].upd(si, newDead);
`ifdef CACHE_NO_FETCH_WA
        // A fill carries every tile, so it clears any partial validity a
        // previous no-fetch allocation of this line left behind.
        validTiles[pack(w)].upd(si, ~0);
`endif

        tagArray[pack(w)].upd(si, TagEntry {
            valid: True,
`ifdef CACHE_NO_FETCH_WA
            // A completed line keeps the dirtiness its written tiles gave it.
            dirty: m_wr[i] || (isCompletion && completionDirty),
`else
            dirty: m_wr[i],
`endif
            tag: t
        });
        touchLRU(si, w);
        wasReadSinceInstall[pack(w)].upd(si, !m_wr[i]);

`ifdef CACHE_NO_FETCH_WA
        if (!isCompletion) begin
`endif
            ctr_cur_valid_lines <= ctr_cur_valid_lines + 1;
            if (m_wr[i]) ctr_cur_dirty_lines <= ctr_cur_dirty_lines + 1;
            if (ctr_cur_valid_lines + 1 > ctr_peak_valid_lines)
                ctr_peak_valid_lines <= ctr_cur_valid_lines + 1;
`ifdef CACHE_NO_FETCH_WA
        end
`endif

`ifdef CACHE_NO_FETCH_WA
        if (isCompletion) completionBusy <= False;
`endif

        pw_m_free.send();
        w_m_free_slot <= i;

        // Hand the merged line to every completion-buffer slot waiting on this
        // MSHR -- primary and secondary alike.
        pw_cb_fill.send();
        w_fill_mshr <= i;
        w_fill_line <= lineData;
    endrule

    // ============================================================
    // Rules — flush
    // ============================================================

    rule doFlushStart (state == S_READY && l1_initialized && flushReq && !flushDone_r
                       && !readReqQ.notEmpty && !writeReqQ.notEmpty && m_valid == 0
                       && !wbQ.notEmpty && writebacksOutstanding == 0
                       && !l2ReqQ.notEmpty && !l2RespQ.notEmpty);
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
                deadMask: deadTiles[pack(activeWay)].sub(si),
`ifdef CACHE_NO_FETCH_WA
                writeMask: validTiles[pack(activeWay)].sub(si),
`else
                writeMask: ~0,
`endif
                // Tagged as a write so its acknowledgement can never be
                // mistaken for a returning line.
                txn: cacheTxn(True, 0)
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

    rule doFlushSend (state == S_FLUSH_SEND && l2RespQ.notEmpty && l2RespQ.first.txn.is_write);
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
            method Action put(L1ReadReq req) if (!flushReq);
                readReqQ.enq(req);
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
        method Action put(L1WriteReq req) if (!flushReq);
            writeReqQ.enq(req);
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

    method Action displayTraffic(UInt#(16) x, UInt#(16) y);
        UInt#(32) dirty_sent_to_l2 = (ctr_evictions > ctr_skipped_writebacks)
                                     ? (ctr_evictions - ctr_skipped_writebacks) : 0;
`ifdef CACHE_NO_FETCH_WA
        UInt#(32) nofetch_allocs = ctr_nofetch_allocs;
        UInt#(32) sector_misses = ctr_sector_misses;
`else
        UInt#(32) nofetch_allocs = 0;
        UInt#(32) sector_misses = 0;
`endif
        $display("CACHE_TRAFFIC {\"x\":%0d,\"y\":%0d,\"hints\":%0d,\"l1_tiles\":%0d,\"read_hits\":%0d,\"read_misses\":%0d,\"write_hits\":%0d,\"write_misses\":%0d,\"cold_read_misses\":%0d,\"cold_write_misses\":%0d,\"nofetch_allocs\":%0d,\"sector_misses\":%0d,\"secondary_hits\":%0d,\"dirty_evictions\":%0d,\"clean_evictions\":%0d,\"dead_evictions\":%0d,\"conflict_evictions\":%0d,\"dirty_writebacks_to_l2\":%0d,\"dead_writebacks_dropped\":%0d}",
                 x, y, pack(rg_hints), rg_active_sets * fromInteger(iLineSize * iNumWays), ctr_read_hits, ctr_read_misses,
                 ctr_write_hits, ctr_write_misses, ctr_cold_read_misses, ctr_cold_write_misses,
                 nofetch_allocs, sector_misses, ctr_secondary_hits, ctr_evictions,
                 ctr_clean_evictions, ctr_dead_evictions, ctr_conflict_evictions,
                 dirty_sent_to_l2, ctr_skipped_writebacks);
    endmethod

    method Action displayStats(UInt#(8) id);
        UInt#(32) total_reads  = ctr_read_hits + ctr_read_misses;
        UInt#(32) total_writes = ctr_write_hits + ctr_write_misses;
        UInt#(32) total_accesses = total_reads + total_writes;
        UInt#(32) total_hits = ctr_read_hits + ctr_write_hits;
        UInt#(32) capacity = rg_active_sets * fromInteger(iLineSize * iNumWays);
        UInt#(32) total_lines = rg_active_sets * fromInteger(iNumWays);
        UInt#(32) cur_valid = ctr_cur_valid_lines;
        UInt#(32) cur_dirty = ctr_cur_dirty_lines;
        UInt#(32) total_replacements = ctr_evictions + ctr_clean_evictions;
        UInt#(32) dirty_sent_to_l2 = (ctr_evictions > ctr_skipped_writebacks)
                                     ? (ctr_evictions - ctr_skipped_writebacks) : 0;
        UInt#(32) peak_tiles = ctr_peak_valid_lines * fromInteger(iLineSize);
        UInt#(32) wasted = (capacity > peak_tiles) ? (capacity - peak_tiles) : 0;
        $display("+----------------------------------------------------------");
        $display("| L1 Cache [PMU %0d]  (%0d tiles, %0d-way, %0d sets, %0d tiles/line)",
                 id, capacity, iNumWays, rg_active_sets, iLineSize);
        $display("+----------------------------------------------------------");
        $display("| Reads:       %6d  (hits: %0d, misses: %0d)", total_reads, ctr_read_hits, ctr_read_misses);
        if (total_reads > 0)
            $display("|   Read hit rate:  %0d%%", ctr_read_hits * 100 / cacheStatsDenominator(total_reads));
        $display("| Writes:      %6d  (hits: %0d, misses: %0d)", total_writes, ctr_write_hits, ctr_write_misses);
        if (total_writes > 0)
            $display("|   Write hit rate: %0d%%", ctr_write_hits * 100 / cacheStatsDenominator(total_writes));
        if (total_accesses > 0)
            $display("| Overall hit rate: %0d%%", total_hits * 100 / cacheStatsDenominator(total_accesses));
        UInt#(32) total_misses = ctr_read_misses + ctr_write_misses;
        UInt#(32) cold_misses = ctr_cold_read_misses + ctr_cold_write_misses;
        UInt#(32) cap_misses  = total_misses - cold_misses;
        if (total_misses > 0) begin
            $display("| Cold-start misses: %0d  (%0d read + %0d write, %0d%% of misses)",
                     cold_misses, ctr_cold_read_misses, ctr_cold_write_misses,
                     cold_misses * 100 / cacheStatsDenominator(total_misses));
            $display("| Capacity misses:   %0d  (%0d%% of misses)",
                     cap_misses, cap_misses * 100 / cacheStatsDenominator(total_misses));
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
                     ctr_useful_evictions * 100 / cacheStatsDenominator(total_replacements));
        end
        $display("|   Dirty writebacks to L2:  %0d  (dirty lines actually sent to L2)",
                 dirty_sent_to_l2);
        $display("|   Dropped (dead) dirty:    %0d  (deallocated data, writeback suppressed)",
                 ctr_skipped_writebacks);
        if (ctr_evictions > 0)
            $display("|   Writeback suppression:   %0d%%  (%0d of %0d dirty evictions dropped)",
                     ctr_skipped_writebacks * 100 / cacheStatsDenominator(ctr_evictions),
                     ctr_skipped_writebacks, ctr_evictions);
        $display("+--");
        $display("| Cycles:      %6d total, %0d busy (%0d%% utilization)",
                 ctr_total_cycles, ctr_busy_cycles,
                 (ctr_total_cycles > 0) ? (ctr_busy_cycles * 100 / cacheStatsDenominator(ctr_total_cycles)) : 0);
        if (total_accesses > 0)
            $display("| Avg cycles/access: %0d", ctr_total_cycles / cacheStatsDenominator(total_accesses));
        $display("+--");
        $display("| Storage utilization:");
        $display("|   Valid lines (end):  %0d / %0d  (%0d / %0d tiles)",
                 cur_valid, total_lines, cur_valid * fromInteger(iLineSize), capacity);
        $display("|   Dirty lines (end):  %0d", cur_dirty);
        $display("|   Peak valid lines:   %0d / %0d  (%0d%% peak utilization)",
                 ctr_peak_valid_lines, total_lines,
                 (total_lines > 0) ? (ctr_peak_valid_lines * 100 / cacheStatsDenominator(total_lines)) : 0);
        $display("|   Wasted capacity:    %0d / %0d tiles never used (%0d%%)",
                 wasted, capacity,
                 (capacity > 0) ? (wasted * 100 / cacheStatsDenominator(capacity)) : 0);
        $display("+----------------------------------------------------------");
    endmethod

endmodule

endpackage
