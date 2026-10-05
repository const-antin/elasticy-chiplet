package L2Stub;

// ============================================================================
// A behavioral stand-in for the shared L2, for tests that instantiate the
// memory unit on its own.
//
// The fabric wires ReconfigurableMemoryUnit's `toL2` to the real
// mkL2Subsystem. A directed unit test has no fabric and wires nothing, so on
// the cache backend the FIRST store's write-allocate miss is unanswerable and
// the unit wedges before emitting anything. That presents as the test timing
// out with no output -- indistinguishable, from the log, from a genuine
// CachePMU bug, which is exactly how it misled once already.
//
// Deliberately NOT mkL2Subsystem: that is 48 PMU ports, a real L2 and an
// off-chip model behind a synthesis boundary, all to answer one client. This
// models the only property the L1 actually depends on -- a line reads back
// what was last written to it, and reads as zeros before that -- and echoes
// the transaction tag, which is what lets the L1 tell a write ack from a
// returning line.
//
// Storage is direct-mapped with tags rather than a flat array over the address
// space, so it needs no initialization pass: the valid bits are one register
// that resets to zero. A tag miss returns zeros, which is the same answer a
// never-written address would give, so a capacity collision degrades to
// "unwritten" rather than to stale data. L2STUB_LINES is far larger than any
// directed test's working set; a test that overflowed it would see a tile come
// back as zeros.
// ============================================================================

import Vector::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import RegFile::*;

import Types::*;
import Parameters::*;
import CacheTypes::*;
import CacheImports::*;

typedef 256 L2STUB_LINES;
typedef TLog#(L2STUB_LINES) L2STUB_IDX_W;

// A couple of cycles, so the L1's miss path is exercised rather than answered
// combinationally. Nothing in the L1 depends on the value.
typedef 2 L2STUB_LATENCY;

(* synthesize *)
module mkL2Stub(Server#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE)));

    RegFile#(Bit#(L2STUB_IDX_W), Vector#(L1_LINE_SIZE, CacheTile)) mem <- mkRegFileFull;
    RegFile#(Bit#(L2STUB_IDX_W), Bit#(VAddrWidth))                 tags <- mkRegFileFull;
    Reg#(Bit#(L2STUB_LINES)) valid <- mkReg(0);

    FIFOF#(CacheLineReq#(L1_LINE_SIZE)) reqQ  <- mkFIFOF;
    FIFOF#(CacheLineResp#(L1_LINE_SIZE)) rspQ <- mkFIFOF;
    Reg#(UInt#(TLog#(TAdd#(L2STUB_LATENCY, 1)))) delay <- mkReg(0);

    function Bit#(L2STUB_IDX_W) idxOf(VirtualAddr a) = truncate(pack(a));

    rule wait_latency (reqQ.notEmpty && delay < fromInteger(valueOf(L2STUB_LATENCY)));
        delay <= delay + 1;
    endrule

    rule serve (reqQ.notEmpty && delay >= fromInteger(valueOf(L2STUB_LATENCY))
                && rspQ.notFull);
        let r = reqQ.first; reqQ.deq;
        delay <= 0;
        let ix = idxOf(r.addr);

        if (r.reqType == CacheReq_Write) begin
            mem.upd(ix, r.data);
            tags.upd(ix, pack(r.addr));
            Bit#(L2STUB_LINES) v = valid;
            v[ix] = 1'b1;
            valid <= v;
            // Acknowledged, like the real L2, so the L1's absorbWriteAck has
            // something to absorb and the two response kinds stay
            // distinguishable by tag rather than by arrival order.
            rspQ.enq(CacheLineResp { data: unpack(0), txn: r.txn });
        end else begin
            Bool hit = (valid[ix] == 1'b1) && (tags.sub(ix) == pack(r.addr));
            rspQ.enq(CacheLineResp {
                data: hit ? mem.sub(ix) : replicate(defaultCacheTile()),
                txn:  r.txn });
        end
    endrule

    interface Put request;
        method Action put(CacheLineReq#(L1_LINE_SIZE) r);
            reqQ.enq(r);
        endmethod
    endinterface
    interface Get response = toGet(rspQ);
endmodule

// ============================================================================
// Shared variant: one backing store and ONE service engine behind N ports,
// served round-robin.
//
// The single-port stub above gives a unit an L2 that is always immediately
// available to it. The real chip has 48 PMUs behind 4 L2 ports reached over a
// seam, so a unit's request queues sit full while other units are served --
// and queue pressure, not latency, is what exposes hold-and-wait between rules
// that need a read response and write-queue space at the same time. Raising
// the single-port stub's latency does NOT reproduce that: the one client is
// never made to wait behind anyone else.
// ============================================================================
module mkSharedL2Stub#(Integer nports, Integer latency)
        (Vector#(n, Server#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE))))
    provisos (Add#(1, _n, n));

    RegFile#(Bit#(L2STUB_IDX_W), Vector#(L1_LINE_SIZE, CacheTile)) mem <- mkRegFileFull;
    RegFile#(Bit#(L2STUB_IDX_W), Bit#(VAddrWidth))                 tags <- mkRegFileFull;
    Reg#(Bit#(L2STUB_LINES)) valid <- mkReg(0);

    Vector#(n, FIFOF#(CacheLineReq#(L1_LINE_SIZE)))  reqQ  <- replicateM(mkFIFOF);
    Vector#(n, FIFOF#(CacheLineResp#(L1_LINE_SIZE))) rspQ  <- replicateM(mkFIFOF);
    Reg#(UInt#(TLog#(n))) rr <- mkReg(0);
    Reg#(UInt#(16)) delay <- mkReg(0);

    function Bit#(L2STUB_IDX_W) idxOf(VirtualAddr a) = truncate(pack(a));

    rule tick (reqQ[rr].notEmpty && delay < fromInteger(latency));
        delay <= delay + 1;
    endrule

    // One engine for every port: a request waits for the engine to come round,
    // which is the pressure the real shared L2 applies.
    rule serve (reqQ[rr].notEmpty && delay >= fromInteger(latency) && rspQ[rr].notFull);
        let r = reqQ[rr].first; reqQ[rr].deq;
        delay <= 0;
        rr <= (rr == fromInteger(nports - 1)) ? 0 : rr + 1;
        let ix = idxOf(r.addr);
        if (r.reqType == CacheReq_Write) begin
            mem.upd(ix, r.data);
            tags.upd(ix, pack(r.addr));
            Bit#(L2STUB_LINES) v = valid; v[ix] = 1'b1; valid <= v;
            rspQ[rr].enq(CacheLineResp { data: unpack(0), txn: r.txn });
        end else begin
            Bool hit = (valid[ix] == 1'b1) && (tags.sub(ix) == pack(r.addr));
            rspQ[rr].enq(CacheLineResp {
                data: hit ? mem.sub(ix) : replicate(defaultCacheTile()),
                txn:  r.txn });
        end
    endrule

    // Rotate past an idle port so one quiet client cannot hold the engine.
    rule skip (!reqQ[rr].notEmpty);
        rr <= (rr == fromInteger(nports - 1)) ? 0 : rr + 1;
    endrule

    Vector#(n, Server#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE))) ports = newVector;
    for (Integer i = 0; i < valueOf(n); i = i + 1)
        ports[i] = (interface Server;
            interface Put request;
                method Action put(CacheLineReq#(L1_LINE_SIZE) r); reqQ[i].enq(r); endmethod
            endinterface
            interface Get response = toGet(rspQ[i]);
        endinterface);
    return ports;
endmodule

endpackage
