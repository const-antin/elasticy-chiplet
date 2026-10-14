package CacheSeam;

// ============================================================================
// The beat format for cache traffic between a fabric node and the L2 node.
//
// Shared by NodeWorker.bsv (the fabric side) and L2Node.bsv (the L2 side) so
// the two cannot disagree about it. A line is serialized one tile per beat:
// a CacheTile is ~1040 bits at SIM_SCALAR_BITS=4 against a 1088-bit WireBits,
// so one tile fits a lane beat with room for the header and no protocol change
// is needed. Eight beats per line also models a realistic L1-to-L2 bus rather
// than a kilobyte-wide one.
//
//   read request  : 1 header beat
//   write request : 1 header beat + L1_LINE_SIZE data beats
//   read response : L1_LINE_SIZE data beats
// ============================================================================

import Vector::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import RWire::*;
import Parameters::*;
import Types::*;
import CacheTypes::*;
import CacheImports::*;
import DamNodeProtocol::*;

// Port routing on the seam.
//
// The header carries the LOCAL client index within its node, not a global one.
// The L2 node then derives the port as channel * CACHE_PMUS_PER_NODE + local,
// which is dense and needs no chip geometry on either side of the seam -- the
// channel number already says which node a beat came from.
//
// This is deliberately separate from address-space identity. The stream half of
// a VirtualAddr is rewritten to a chip-wide value in ModernHeteroSystem, so
// PMUs in different nodes cannot alias each other's tiles; that is about which
// TILES a PMU owns. This constant is about which L2 PORT answers it. Conflating
// the two is what made the first attempt need a global id here.
`ifndef CACHE_PMUS_PER_NODE
`define CACHE_PMUS_PER_NODE 4
`endif
typedef `CACHE_PMUS_PER_NODE CACHE_PMUS_PER_NODE_T;

// A beat is a tagged UNION, not a struct carrying both shapes.
//
// The struct version packed to 1098 bits against a 1088-bit WireBits and would
// not compile: a header beat was paying for a tile it does not carry and a data
// beat for an address it does not need. A union sizes to the larger arm plus a
// tag -- about 1033 bits -- which fits with room to spare and stops the header
// fields from competing with the payload for width.
typedef struct {
    Bool                is_write;
    UInt#(8)            pmu;       // local index within the sending node
    VirtualAddr         addr;
    Bit#(L1_LINE_SIZE)  deadMask;
    Bit#(L1_LINE_SIZE)  writeMask;
    CacheTxnId          txn;
} L2Header deriving (Bits, Eq, FShow);

typedef union tagged {
    L2Header  Hdr;
    CacheTile Data;
} L2Beat deriving (Bits, Eq, FShow);

function L2Beat cacheHeaderBeat(Bool is_write, UInt#(8) pmu, VirtualAddr addr,
                                Bit#(L1_LINE_SIZE) deadMask, Bit#(L1_LINE_SIZE) writeMask, CacheTxnId txn);
    return tagged Hdr L2Header { is_write: is_write, pmu: pmu, addr: addr,
                                 deadMask: deadMask, writeMask: writeMask, txn: txn };
endfunction

function L2Beat cacheDataBeat(CacheTile t) = tagged Data t;


// ============================================================================
// Node side of the seam
//
// Multiplexes this node's PMU cache clients onto one request lane and
// demultiplexes the responses off one response lane. Returns a LaneReport per
// lane so NodeWorker can drop them straight into its existing lane vector and
// end_cycle's rx/tx aggregation needs no special case.
//
// Responses are routed by the PMU index the L2 stamps into the response header,
// NOT by the order requests were issued. Several PMUs share a channel and
// mkL2Subsystem arbitrates round-robin across its ports, so it may finish their
// requests in a different order than they arrived. Matching by issue order
// therefore hands a line to the wrong PMU, and because both PMUs then have a
// plausible tile the failure surfaces far away -- as two streams into a
// BinaryMap disagreeing about their stop tokens, with every individual stop
// level still a legal one.
//
// inflight is kept purely as flow control: it bounds how many requests a
// channel may have outstanding.
// ============================================================================

interface CacheSeamNode;
    // Did the request lane move a beat this cycle?
    method Bool req_sent;
    // Did the response lane take one?
    method Bool rsp_received;
endinterface

typedef enum { SEAM_HDR, SEAM_DATA } SeamPhase deriving (Bits, Eq, FShow);

module mkCacheSeamNode#(
        Vector#(n, Client#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE))) toL2,
        Integer req_lane,
        Integer rsp_lane,
        RWire#(Bit#(2112)) frame)(CacheSeamNode)
    provisos (Add#(1, _n, n));

    Integer line = valueOf(L1_LINE_SIZE);
    Bit#(2112) command = fromMaybe(0, frame.wget);

    // ---- request side ----
    Reg#(SeamPhase) tx_phase <- mkReg(SEAM_HDR);
    Reg#(UInt#(TLog#(TAdd#(L1_LINE_SIZE, 1)))) tx_count <- mkReg(0);
    Reg#(CacheLineReq#(L1_LINE_SIZE)) tx_req <- mkRegU;
    Reg#(Bool) tx_busy <- mkReg(False);
    Reg#(UInt#(8)) tx_local <- mkReg(0);
    Reg#(UInt#(TLog#(n))) tx_rr <- mkReg(0);
    FIFOF#(UInt#(TLog#(n))) inflight <- mkSizedFIFOF(4);
    PulseWire tx_moved <- mkPulseWire;
    PulseWire tx_took  <- mkPulseWire;
    PulseWire rx_moved <- mkPulseWire;

    // One rule per client rather than a loop with a first-come flag: the loop
    // is unrolled at elaboration, so a flag would be constant-folded and only
    // client 0 would ever be read. Separate rules let BSC arbitrate, and since
    // they all write tx_req they are mutually exclusive -- one request starts
    // per cycle. Round-robin fairness comes from tx_rr gating.
    for (Integer i = 0; i < valueOf(n); i = i + 1)
        rule tx_take (!tx_busy && inflight.notFull
                      && (tx_rr == fromInteger(i) || valueOf(n) == 1));
            let r <- toL2[i].request.get();
            tx_req   <= r;
            tx_local <= fromInteger(i);
            tx_busy  <= True;
            tx_phase <= SEAM_HDR;
            tx_count <= 0;
            inflight.enq(fromInteger(i));
            tx_took.send();
`ifdef CACHE_SEAM_TRACE
            $display("[SEAM] node took request from local pmu=%0d", i);
`endif
            tx_rr <= (fromInteger(i) == fromInteger(valueOf(n) - 1)) ? 0
                                                                     : fromInteger(i) + 1;
        endrule

    // A client with nothing to send must not stall the rotation, or one idle
    // PMU would block every other PMU on this node behind it.
    //
    // The !tx_took guard is what makes this safe. Both this rule and tx_take
    // write tx_rr, so BSC makes them mutually exclusive; without the guard this
    // one is always ready and always wins, and tx_take never fires at all. That
    // is not a slow seam, it is a silent one: no request ever leaves the node,
    // every PMU waits forever on its first miss, and the run hangs with the L2
    // node's log still empty. Reading the pulse orders this rule after tx_take
    // and makes the two genuinely exclusive rather than merely conflicting.
    rule tx_skip (!tx_busy && !tx_took);
        tx_rr <= (tx_rr == fromInteger(valueOf(n) - 1)) ? 0 : tx_rr + 1;
    endrule

    rule tx_header (tx_busy && tx_phase == SEAM_HDR
                    && isValid(frame.wget) && command[1088 + req_lane] == 1);
        node_output(fromInteger(req_lane), zeroExtend(pack(cacheHeaderBeat(
            tx_req.reqType == CacheReq_Write, tx_local,
            tx_req.addr, tx_req.deadMask, tx_req.writeMask, tx_req.txn))));
        tx_moved.send();
`ifdef CACHE_SEAM_TRACE
        $display("[SEAM] node tx hdr lane=%0d pmu=%0d write=%0d stream=%0d idx=%0d",
                 req_lane, tx_local, pack(tx_req.reqType == CacheReq_Write),
                 tx_req.addr.stream.id, tx_req.addr.tile_idx);
`endif
        // A read is complete at its header; a write still owes its payload.
        if (tx_req.reqType == CacheReq_Write) tx_phase <= SEAM_DATA;
        else tx_busy <= False;
    endrule

    rule tx_data (tx_busy && tx_phase == SEAM_DATA
                  && isValid(frame.wget) && command[1088 + req_lane] == 1);
        node_output(fromInteger(req_lane),
                    zeroExtend(pack(cacheDataBeat(tx_req.data[tx_count]))));
        tx_moved.send();
        if (tx_count + 1 == fromInteger(line)) begin
            tx_busy  <= False;
            tx_phase <= SEAM_HDR;
        end else
            tx_count <= tx_count + 1;
    endrule

    // ---- response side ----
    Reg#(SeamPhase) rx_phase <- mkReg(SEAM_HDR);
    Reg#(UInt#(TLog#(TAdd#(L1_LINE_SIZE, 1)))) rx_count <- mkReg(0);
    Reg#(CacheTxnId) rx_txn <- mkReg(cacheTxn(False, 0));
    // Held at the wire width rather than TLog#(n): narrowing it here would make
    // the module carry an Add proviso on its callers for no gain, and Vector
    // select already accepts a wider index.
    Reg#(UInt#(8)) rx_pmu <- mkReg(0);
    Reg#(Vector#(L1_LINE_SIZE, CacheTile)) rx_line <- mkRegU;

    rule rx_beat (isValid(frame.wget) && command[64 + rsp_lane] == 1);
        let raw <- node_input(fromInteger(rsp_lane));
        L2Beat b = unpack(truncate(raw));
        rx_moved.send();
`ifdef CACHE_SEAM_TRACE
        $display("[SEAM] node rx beat lane=%0d", rsp_lane);
`endif
        case (b) matches
            tagged Hdr .h: begin
                rx_txn <= h.txn;
                // A write acknowledgement carries no payload, so it is
                // delivered on its header; only a fill has beats to collect.
                rx_pmu <= h.pmu;
                // The L2 stamps a local index back into the response header.
                // A value past this node's client count would silently alias
                // to another PMU through the Vector select and hand it someone
                // else's line, so it is reported rather than tolerated --
                // check_log fails the run on "ERROR:".
                if (h.pmu >= fromInteger(valueOf(n)))
                    $display("ERROR: seam response names local pmu %0d, past this node's %0d clients",
                             h.pmu, valueOf(n));
                if (h.is_write) begin
                    toL2[h.pmu].response.put(
                        CacheLineResp { data: unpack(0), txn: h.txn });
                    inflight.deq;
                end else begin
                    rx_count <= 0;
                    rx_phase <= SEAM_DATA;
                end
            end
            tagged Data .t: begin
                Vector#(L1_LINE_SIZE, CacheTile) nl = rx_line;
                nl[rx_count] = t;
                rx_line <= nl;
                if (rx_count + 1 == fromInteger(line)) begin
                    toL2[rx_pmu].response.put(
                        CacheLineResp { data: nl, txn: rx_txn });
                    inflight.deq;
                    rx_phase <= SEAM_HDR;
                end else
                    rx_count <= rx_count + 1;
            end
        endcase
    endrule

    method Bool req_sent     = tx_moved;
    method Bool rsp_received = rx_moved;
endmodule

endpackage
