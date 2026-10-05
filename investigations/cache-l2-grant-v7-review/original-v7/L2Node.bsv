package L2Node;

// ============================================================================
// The chip-wide L2 as its own DAM node.
//
// mkL2Subsystem is one L2, one off-chip memory and a 36-to-L2_NUM_PORTS mux
// serving every PMU on the chip. The monolithic build instantiates it inside
// ModernHeteroSystem, which is correct there because one system is one chip.
// Under DAM it cannot live there: ModernHeteroSystem is built per node and
// takes NUM_PMUS_X/Y from the generated per-node LAYOUT_* constants, so an
// instantiation inside it would quietly produce one small L2 per node -- a
// banked design chosen by accident rather than on purpose, and one that would
// build and run without looking wrong.
//
// So the L2 gets a node of its own. It is built with the CHIP-WIDE PMU grid as
// its chip-wide CACHE_* defines, which size L2MUX_NUM_PMU as nodes times the
// largest per-node PMU count -- 48 here, with the ports of the smaller nodes
// left unused -- and
// it instantiates no tiles.
//
// Wire format
// -----------
// A line is L1_LINE_SIZE CacheTiles and a CacheTile is ~1040 bits at
// SIM_SCALAR_BITS=4, so a whole line is ~8.3 Kbit -- far past one lane beat,
// and wrong anyway, because no real L1-to-L2 bus is a kilobyte wide. Lines are
// therefore serialized one tile per beat, which fits the existing 1088-bit
// WireBits with room for the beat header and needs no wire change.
//
//   read  request : 1 header beat
//   write request : 1 header beat + L1_LINE_SIZE data beats
//   read response : L1_LINE_SIZE data beats
//
// Lane k*2 carries requests in from fabric node k; lane k*2+1 carries
// responses out to it. Each fabric node muxes its own PMU tiles (at most four,
// for a 2x2 interior node) onto its single channel, so one channel serves
// several PMUs and the header names which.
// ============================================================================

import Vector::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import RWire::*;
import ConfigReg::*;

import Parameters::*;
import Types::*;
import CacheTypes::*;
import CacheImports::*;
import DamNodeProtocol::*;
import CacheSeam::*;

// L2Beat, L2Header and the beat constructors come from CacheSeam, so the two
// sides of the seam cannot disagree about the format. A duplicate definition
// here shadowed the shared one and silently reintroduced the oversized struct.

// Per-channel reassembly of an inbound request.
typedef enum { RX_HEADER, RX_DATA } RxState deriving (Bits, Eq, FShow);

// Per-channel serialization of an outbound response.
typedef enum { TX_IDLE, TX_HDR, TX_DATA } TxState deriving (Bits, Eq, FShow);

`ifndef CACHE_L2_CHANNELS
`define CACHE_L2_CHANNELS 16
`endif
typedef `CACHE_L2_CHANNELS CACHE_L2_CHANNELS_T;
// Must match Design.l2_cache_lane_base(): the generated links address these.
// 16 rather than 8 -- see that function for why the boundary lane was losing
// beats.
// Must equal Design.l2_cache_lane_base(): above the nominal 1x1 mesh lanes of
// either transport (8 legacy, 20 hybrid).
typedef 24 CACHE_L2_LANE_BASE;

interface CacheSeamChannel;
    // Did this channel take a beat in this cycle?
    method Bool received;
    // Did it send one?
    method Bool sent;
    // Mid-transfer, so the node must not report itself finished.
    method Bool busy;
endinterface

// One seam channel. `frame` is the driver's per-cycle command word, exactly as
// mkNodeExternalLane uses it: a lane only moves when its bit is set, so one
// blocked channel cannot stall the socket exchange or another channel.
module mkL2NodeChannel#(L2Subsystem l2,
                        Integer k,
                        Integer num_channels,
                        RWire#(Bit#(2112)) frame)(CacheSeamChannel);

    Integer line = valueOf(L1_LINE_SIZE);
    Integer ppn  = valueOf(CACHE_PMUS_PER_NODE_T);

    // This channel's own L2 ports, sliced out at elaboration.
    //
    // The channel says which node a beat came from and the header says which
    // of that node's PMUs, so the port follows without any chip geometry here
    // -- but HOW that index is formed decides whether the sixteen channels can
    // run at once. Computing a port number and indexing the whole 48-entry
    // vector with it leaves BSC unable to prove channel k touches only its own
    // three ports, so it assumes any channel might reach any port: every
    // channel's rx_beat then conflicts with every other's on all 48 request
    // methods (47 G0010 urgency warnings), and the chip-wide L2 accepts one
    // beat per cycle at a fixed priority with channel 0 first. Reading the
    // three ports out by STATIC index and indexing only the slice keeps the
    // dynamic part inside this channel, and the channels become independent.
    if ((k + 1) * ppn > valueOf(L2MUX_NUM_PMU))
        error("L2 seam channel " + integerToString(k) + " needs ports up to "
              + integerToString((k + 1) * ppn - 1)
              + " but L2MUX_NUM_PMU is " + integerToString(valueOf(L2MUX_NUM_PMU))
              + "; CACHE_CHIP_NUM_PMU must be at least channels * CACHE_PMUS_PER_NODE");
    Vector#(CACHE_PMUS_PER_NODE_T,
            Server#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE)))
        myPorts = newVector;
    for (Integer i = 0; i < ppn; i = i + 1)
        myPorts[i] = l2.pmu_ports[k * ppn + i];

    // The global port number, for tracing only -- nothing indexes with it.
    function Integer seamPort(Integer local_ix) = k * ppn + local_ix;
    // Seams sit above the eight nominal mesh lanes the bridge reserves for the
    // L2's 1x1 geometry. Design.l2_cache_lane_base() uses the same base, which
    // is what makes the generated links address these lanes.
    Integer in_lane  = valueOf(CACHE_L2_LANE_BASE) + 2 * k;
    Integer out_lane = valueOf(CACHE_L2_LANE_BASE) + 2 * k + 1;
    Bit#(2112) command = fromMaybe(0, frame.wget);

    Reg#(RxState) rx <- mkReg(RX_HEADER);
    Reg#(UInt#(TLog#(TAdd#(L1_LINE_SIZE, 1)))) rx_count <- mkReg(0);
    Reg#(L2Header) rx_hdr <- mkRegU;
    Reg#(Vector#(L1_LINE_SIZE, CacheTile)) rx_line <- mkRegU;

    Reg#(TxState) tx <- mkReg(TX_IDLE);
    Reg#(UInt#(TLog#(TAdd#(L1_LINE_SIZE, 1)))) tx_count <- mkReg(0);
    Reg#(Vector#(L1_LINE_SIZE, CacheTile)) tx_line <- mkRegU;
    Reg#(CacheTxnId) tx_txn <- mkReg(cacheTxn(False, 0));
    Reg#(UInt#(8)) tx_local <- mkReg(0);
    Reg#(Bool) busy_r <- mkConfigReg(False);
    PulseWire moved_in  <- mkPulseWire;
    PulseWire moved_out <- mkPulseWire;

    // A read request is complete at its header; a write waits for its payload.
    // Either way the request goes to the port the header names, so the several
    // PMUs sharing this channel stay distinguishable.
    rule rx_beat (isValid(frame.wget) && command[64 + in_lane] == 1);
        let raw <- node_input(fromInteger(in_lane));
        L2Beat b = unpack(truncate(raw));
        moved_in.send();
`ifdef CACHE_SEAM_TRACE
        $display("[L2] chan=%0d rx beat on lane=%0d", k, in_lane);
`endif
        case (b) matches
            tagged Hdr .h: begin
                // A read is complete at its header; a write still owes its
                // payload, so the header is held until the line arrives.
                if (h.is_write) begin
                    rx_hdr   <= h;
                    rx_count <= 0;
                    rx       <= RX_DATA;
                end else
                    begin
`ifdef CACHE_SEAM_TRACE
                    $display("[L2] chan=%0d READ local=%0d stream=%0d idx=%0d",
                             k, h.pmu, h.addr.stream.id, h.addr.tile_idx);
`endif
                    if (h.pmu >= fromInteger(ppn))
                        $display("ERROR: L2 chan %0d read names local pmu %0d, past CACHE_PMUS_PER_NODE %0d",
                                 k, h.pmu, ppn);
                    CacheLineReq#(L1_LINE_SIZE) rq = CacheLineReq {
                        reqType: CacheReq_Read, addr: h.addr,
                        data: unpack(0), deadMask: h.deadMask, writeMask: h.writeMask, txn: h.txn };
                    // Static indices under a comparison, not myPorts[dynamic].
                    // A dynamic index would need a TLog#(ppn)-wide value, which
                    // for ppn=3 spans 0..3 and leaves BSC generating an
                    // out-of-range arm that can never fire -- the same G0021
                    // this build now rejects. This way every call site is a
                    // constant port and BSC knows exactly which three this
                    // channel touches.
                    for (Integer i = 0; i < ppn; i = i + 1)
                        if (h.pmu == fromInteger(i)) myPorts[i].request.put(rq);
                    end
            end
            tagged Data .t: begin
                Vector#(L1_LINE_SIZE, CacheTile) nl = rx_line;
                nl[rx_count] = t;
                rx_line <= nl;
                if (rx_count + 1 == fromInteger(line)) begin
                    if (rx_hdr.pmu >= fromInteger(ppn))
                        $display("ERROR: L2 chan %0d write names local pmu %0d, past CACHE_PMUS_PER_NODE %0d",
                                 k, rx_hdr.pmu, ppn);
                    CacheLineReq#(L1_LINE_SIZE) wq = CacheLineReq {
                        reqType: CacheReq_Write, addr: rx_hdr.addr,
                        data: nl, deadMask: rx_hdr.deadMask, writeMask: rx_hdr.writeMask, txn: rx_hdr.txn };
                    for (Integer i = 0; i < ppn; i = i + 1)
                        if (rx_hdr.pmu == fromInteger(i)) myPorts[i].request.put(wq);
                    rx <= RX_HEADER;
                end else
                    rx_count <= rx_count + 1;
            end
        endcase
    endrule

    // One rule per PMU port on this channel rather than a loop with a
    // compile-time flag: the loop is unrolled during elaboration, so a
    // `taken` guard would be constant-folded and only the first port would
    // ever be read. Separate rules let BSC arbitrate, and since they all
    // write tx they are mutually exclusive, so exactly one response starts
    // serializing per cycle.
    //
    // The ports belonging to this channel are the contiguous block
    // [k*PPN, (k+1)*PPN), matching seamPort above. Striding by the channel
    // count instead -- as this first did -- reads other nodes' ports and
    // returns their lines down the wrong seam.
    for (Integer i = 0; i < ppn; i = i + 1) begin
        rule tx_take (tx == TX_IDLE);
            let r <- myPorts[i].response.get();
            tx_line  <= r.data;
            tx_txn   <= r.txn;
            // Which PMU this answer belongs to, recovered from the port. The
            // receiving node cannot infer it: mkL2Subsystem arbitrates
            // round-robin across its ports and may finish requests in a
            // different order than they arrived, so several PMUs sharing a
            // channel can have their answers reordered.
            tx_local <= fromInteger(i);
            tx_count <= 0;
            tx       <= TX_HDR;
        endrule
    end

    // Every response leads with a header. The receiving node needs the txn to
    // hand back to its L1, and needs to know whether a payload follows: a write
    // acknowledgement has none, so sending the line unconditionally would both
    // waste eight beats of seam bandwidth and desynchronise the receiver.
    rule tx_header (tx == TX_HDR && isValid(frame.wget)
                    && command[1088 + out_lane] == 1);
        node_output(fromInteger(out_lane), zeroExtend(pack(cacheHeaderBeat(
            tx_txn.is_write, tx_local, unpack(0), 0, 0, tx_txn))));
        moved_out.send();
`ifdef CACHE_SEAM_TRACE
        $display("[L2] chan=%0d tx hdr write=%0d", k, pack(tx_txn.is_write));
`endif
        tx <= tx_txn.is_write ? TX_IDLE : TX_DATA;
    endrule

    rule tx_beat (tx == TX_DATA && isValid(frame.wget)
                  && command[1088 + out_lane] == 1);
        node_output(fromInteger(out_lane),
                    zeroExtend(pack(cacheDataBeat(tx_line[tx_count]))));
        moved_out.send();
        if (tx_count + 1 == fromInteger(line)) tx <= TX_IDLE;
        else tx_count <= tx_count + 1;
    endrule

    // busy is a REGISTER, and a ConfigReg specifically. Both halves are
    // load-bearing, and getting the second half wrong silently killed one
    // channel for the length of a debugging session.
    //
    // Returning (tx != TX_IDLE) || (rx != RX_HEADER) directly from the method
    // reads the very registers these rules write, which forces the node's
    // end_cycle -- the only caller -- to be scheduled BEFORE them. But
    // end_cycle also reads received and sent, which are pulses these rules
    // send, forcing it AFTER. BSC breaks the contradiction by making end_cycle
    // and a seam rule mutually exclusive, and end_cycle is the more urgent, so
    // the seam rule never fires at all.
    //
    // Moving the value into a register written by its own rule does NOT fix
    // that on its own: with a plain Reg the cycle is still there, one rule
    // longer.
    //
    //   rx_beat -> end_cycle     rx_beat sends a pulse end_cycle reads
    //   end_cycle -> track_busy  end_cycle reads busy_r, track_busy writes it
    //   track_busy -> rx_beat    track_busy reads rx, rx_beat writes it
    //
    // BSC broke that loop on channel 0 by making seams_0_rx_beat conflict with
    // end_cycle, which fires every cycle -- so channel 0 could never receive a
    // beat, and said so as a G0021 "rule can never fire" warning that nothing
    // was checking. On the other channels it broke the same loop at the
    // track_busy edge instead, which only costs a stale busy sample, so
    // exactly one of sixteen identical channels was dead. Node 0's single L2
    // request sat in the driver's channel forever, its L1 stayed in
    // S_FILL_WAIT, and the whole fabric deadlocked at about cycle 6000.
    //
    // A ConfigReg removes the middle edge: its read is not ordered against its
    // write, so end_cycle may sample it in any order relative to track_busy
    // and the loop is gone. The value read is the state entering the cycle,
    // which is conservative in the right direction -- a transfer that starts
    // this cycle still reads busy on the next one.
    rule track_busy;
        busy_r <= (tx != TX_IDLE) || (rx != RX_HEADER);
    endrule

    method Bool received = moved_in;
    method Bool sent     = moved_out;
    method Bool busy     = busy_r;
endmodule

// ============================================================================
// The L2 node
//
// One mkL2Subsystem and nothing else: no tiles, no interconnect, no scheduler.
// It answers CACHE_L2_CHANNELS seams, one per fabric node, and is the only
// off-chip credit client on the cache backend -- every PMU's misses funnel
// through here, which is why CachePMU reports no want of its own.
//
// It still speaks the whole node protocol, because the driver sends location,
// configuration and start to every node it spawns and checks the
// acknowledgement bits. Those are accepted and discarded: the L2 has no
// placement and no instructions.
//
// Nominal geometry is 1x1, so the bridge reserves 4*(1+1) = 8 mesh lanes that
// this node never uses; the seams sit above them at CACHE_L2_LANE_BASE. Paying
// eight unused lane slots is cheaper than giving the bridge a second geometry
// convention to understand.
// ============================================================================


(* synthesize *)
module mkDamL2Node(Empty);
    L2Subsystem l2 <- mkL2Subsystem;
    RWire#(Bit#(2112)) frame <- mkRWire;
    Reg#(Bit#(64)) cycle <- mkReg(0);
    PulseWire configured <- mkPulseWire;
    PulseWire started <- mkPulseWire;
    PulseWire located <- mkPulseWire;
    PulseWire statistics_printed <- mkPulseWire;

    Integer channels = valueOf(CACHE_L2_CHANNELS_T);
    if (valueOf(CACHE_L2_LANE_BASE) + 2 * channels > 1024)
        error("L2 node seam lanes exceed the 1024-lane capacity");
    if (valueOf(CACHE_L2_LANE_BASE) < damL2MeshLanes())
        error("L2 seam base overlaps the nominal 1x1 mesh lanes");

    rule begin_cycle;
        let command <- damL2Begin(valueOf(CACHE_L2_LANE_BASE), channels);
        frame.wset(command);
    endrule
    Bit#(8) opcode = truncate(fromMaybe(0, frame.wget));

`ifdef OFFCHIP_EXTERNAL_POOL
    // The L2 is the chip's only off-chip client here, so the chip-wide pool
    // arbitrates for it alone. Grants ride the begin frame's reserved word and
    // wants ride spare status bits, exactly as a fabric node's clients do.
    // Unguarded, because both grant methods are declared always_enabled: a
    // rule predicate here leaves BSC unable to prove they are called every
    // cycle (G0015) and the credit interface is then driven with an unproven
    // enable. fromMaybe covers the no-frame case correctly on its own -- no
    // command word means no grant.
    (* no_implicit_conditions, fire_when_enabled *)
    rule offchip_grants;
        Bit#(2112) cmd = fromMaybe(0, frame.wget);
        l2.offchip_read_credit_grant(cmd[32] == 1);
        l2.offchip_write_credit_grant(cmd[40] == 1);
    endrule
`else
    rule offchip_local_grants;
        l2.offchip_read_credit_grant(True);
        l2.offchip_write_credit_grant(True);
    endrule
`endif

    // Accepted and discarded: the L2 has no placement and no instructions, but
    // the driver sends all three to every node and checks the acknowledgements.
    rule take_location (isValid(frame.wget) && opcode == 4);
        let xy <- node_location;
        let corner <- node_corner;
        located.send;
    endrule
    rule take_config (isValid(frame.wget) && opcode == 1);
        let cfg <- node_config;
        configured.send;
    endrule
    rule take_start (isValid(frame.wget) && opcode == 2);
        started.send;
    endrule
    // v8: the driver asks once, after collective completion, for final counters.
    rule print_final_stats (isValid(frame.wget) && opcode == 5);
        l2.displayStats;
        statistics_printed.send;
    endrule

    Vector#(CACHE_L2_CHANNELS_T, CacheSeamChannel) seams = newVector;
    for (Integer k = 0; k < channels; k = k + 1)
        seams[k] <- mkL2NodeChannel(l2, k, channels, frame);

    rule end_cycle (isValid(frame.wget));
        Bit#(1024) rx = 0;
        Bit#(1024) tx = 0;
        Bool busy = False;
        for (Integer k = 0; k < channels; k = k + 1) begin
            rx[valueOf(CACHE_L2_LANE_BASE) + 2 * k]     = pack(seams[k].received);
            tx[valueOf(CACHE_L2_LANE_BASE) + 2 * k + 1] = pack(seams[k].sent);
            busy = busy || seams[k].busy;
        end
        Bit#(32) status = 0;
        status[0] = 1;                       // initialized: nothing to load
        status[1] = pack(!busy);             // finished when no seam is mid-transfer
        if (rx != 0 || tx != 0 || busy) status[2] = 1;
        Bit#(32) read_wants = 0;
        Bit#(32) write_wants = 0;
`ifdef OFFCHIP_EXTERNAL_POOL
        // The L2 is one off-chip client. v7 moved its wants out of status.
        read_wants[0] = pack(l2.offchip_read_credit_wanted());
        write_wants[0] = pack(l2.offchip_write_credit_wanted());
`endif
        status[3] = pack(configured);
        status[4] = pack(started);
        status[5] = pack(located);
        status[6] = pack(statistics_printed);
        node_end_v7(cycle, status, rx, tx, read_wants, write_wants);
        cycle <= cycle + 1;
    endrule
endmodule

endpackage
