package PrivateLinkPerfTest;

import Vector::*;
import GetPut::*;
import CommitIfc::*;
import Parameters::*;
import ModernHeteroSystemImports::*;
import Types::*;
import HybridVCTypes::*;
import HybridVCNode::*;
import HybridVCMesh::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridVCTransportNode::*;
import HybridUpperVCNode::*;
import HybridUpperVCRouter::*;
import HybridVCRegisteredEdge::*;
import HybridSystemFabric::*;

// Measures private-link interconnect performance using production Elasticy
// router/transport/upper-router modules (mkHybridSystemTransport,
// mkHybridSystemTransportBypass, mkHybridVCMeshConnections,
// mkHybridUpperVCNodeWithSetup, mkHybridRegisteredEdge) compiled with
// HYBRID_VC + HYBRID_HIERARCHICAL (HYBRID_LOCAL_WIDTH=6, HYBRID_LOCAL_HEIGHT=6).
//
// Chip 0 instantiates a 6x2 local mesh (x=0..5, y=0..1) + upper router at (0,0).
// Chip 1 instantiates a 2x1 local mesh (x=6..7, y=0)    + upper router at (6,0).
// Both chips connect via registered gateway links and a registered inter-chip
// upper-router package link (identical link protocol to DamHybridEdge).
//
// Four sequential settings, 2000 data tiles (+ 1 EndToken) each:
//   (0) Same chip, self-loopback (unit -> itself):       Chip0(1,0) -> Chip0(1,0), 0 hops
//   (1) Same chip, direct neighbor:                      Chip0(1,0) -> Chip0(2,0), 1 hop
//   (2) Same chip, distant grid (>= 6 Manhattan hops):   Chip0(0,0) -> Chip0(5,1), 6 hops
//   (3) Cross-chip via hierarchical upper interconnect:  Chip0(1,0) -> Chip1(7,0)

`ifndef PERF_NUM_TILES
`define PERF_NUM_TILES 2000
`endif

// Bidirectional 1-cycle registered chiplet boundary link using production
// HybridRegisteredEdge adapters (same registered protocol as DamHybridEdge).
module mkRegisteredChipletLink#(HybridMeshEdge a_phys, HybridMeshEdge b_phys)(Empty);
    HybridRegisteredEdge ae <- mkHybridRegisteredEdge(a_phys);
    HybridRegisteredEdge be <- mkHybridRegisteredEdge(b_phys);

    Reg#(Maybe#(HybridDataFlit)) a2b_data <- mkReg(tagged Invalid);
    Reg#(Maybe#(HybridDataFlit)) b2a_data <- mkReg(tagged Invalid);
    Wire#(Maybe#(HybridDataFlit)) a2b_data_next <- mkDWire(tagged Invalid);
    Wire#(Maybe#(HybridDataFlit)) b2a_data_next <- mkDWire(tagged Invalid);

    Vector#(3, Reg#(Maybe#(HybridControlWord))) a2b_ctrl <- replicateM(mkReg(tagged Invalid));
    Vector#(3, Reg#(Maybe#(HybridControlWord))) b2a_ctrl <- replicateM(mkReg(tagged Invalid));
    Vector#(3, Wire#(Maybe#(HybridControlWord))) a2b_ctrl_next <- replicateM(mkDWire(tagged Invalid));
    Vector#(3, Wire#(Maybe#(HybridControlWord))) b2a_ctrl_next <- replicateM(mkDWire(tagged Invalid));

    Reg#(Bit#(TAdd#(HybridDataVCs, 3))) af <- mkReg(0);
    Reg#(Bit#(TAdd#(HybridDataVCs, 3))) bf <- mkReg(0);

    rule allow_edges;
        ae.permissions(4'b1111);
        be.permissions(4'b1111);
    endrule

    rule drive_feedback;
        ae.feedback_in(bf);
        be.feedback_in(af);
    endrule

    rule reg_feedback;
        af <= ae.feedback_out;
        bf <= be.feedback_out;
    endrule

    rule send_a2b_data;
        let f = ae.data_out.dataout;
        ae.data_out.ack;
        a2b_data_next <= tagged Valid f;
    endrule
    rule deliver_a2b_data;
        a2b_data <= a2b_data_next;
        if (a2b_data matches tagged Valid .f) be.data_in.put(f);
    endrule

    rule send_b2a_data;
        let f = be.data_out.dataout;
        be.data_out.ack;
        b2a_data_next <= tagged Valid f;
    endrule
    rule deliver_b2a_data;
        b2a_data <= b2a_data_next;
        if (b2a_data matches tagged Valid .f) ae.data_in.put(f);
    endrule

    for (Integer c = 0; c < 3; c = c + 1) begin
        rule send_a2b_ctrl;
            let f = ae.control_out[c].dataout;
            ae.control_out[c].ack;
            a2b_ctrl_next[c] <= tagged Valid f;
        endrule
        rule deliver_a2b_ctrl;
            a2b_ctrl[c] <= a2b_ctrl_next[c];
            if (a2b_ctrl[c] matches tagged Valid .f) be.control_in[c].put(f);
        endrule

        rule send_b2a_ctrl;
            let f = be.control_out[c].dataout;
            be.control_out[c].ack;
            b2a_ctrl_next[c] <= tagged Valid f;
        endrule
        rule deliver_b2a_ctrl;
            b2a_ctrl[c] <= b2a_ctrl_next[c];
            if (b2a_ctrl[c] matches tagged Valid .f) ae.control_in[c].put(f);
        endrule
    end
endmodule

typedef struct {
    UInt#(4) src_chip;
    UInt#(4) src_lx;
    UInt#(4) src_ly;
    UInt#(4) dst_chip;
    UInt#(4) dst_lx;
    UInt#(4) dst_ly;
    UInt#(8) hops;
} PerfCase deriving (Bits, Eq);

module mkPrivateLinkPerfTest(Empty);
    Integer chip_stride = valueOf(HETERO_IC_WIDTH); // 6 (= HYBRID_LOCAL_WIDTH)
    UInt#(32) num_tiles = fromInteger(`PERF_NUM_TILES);
    UInt#(32) total_msgs = num_tiles + 1; // data tiles + EndToken

    Location loc0 = Location { x: 0, y: 0 };
    Location loc1 = Location { x: fromInteger(chip_stride), y: 0 };

    // Chip 0: 6x2 local mesh (12 production transport nodes, checkerboard phase)
    Vector#(2, Vector#(6, HybridTransportNode#(HybridSystemSourceSlots))) chip0_nodes = newVector;
    Vector#(2, Vector#(6, HybridVCNode#(HybridSystemSourceSlots))) chip0_routers = newVector;
    for (Integer y = 0; y < 2; y = y + 1) begin
        chip0_nodes[y] = newVector;
        chip0_routers[y] = newVector;
        for (Integer x = 0; x < 6; x = x + 1) begin
            Location here = Location { x: fromInteger(x), y: fromInteger(y) };
            let t <- ((x + y) % 2 == 0)
                ? mkHybridSystemTransport(here)
                : mkHybridSystemTransportBypass(here);
            chip0_nodes[y][x] = t;
            chip0_routers[y][x] = t.fabric;
        end
    end
    let chip0_edges <- mkHybridVCMeshConnections(chip0_routers);

    // Chip 1: 2x1 local mesh (2 production transport nodes, checkerboard phase)
    Vector#(1, Vector#(2, HybridTransportNode#(HybridSystemSourceSlots))) chip1_nodes = newVector;
    Vector#(1, Vector#(2, HybridVCNode#(HybridSystemSourceSlots))) chip1_routers = newVector;
    chip1_nodes[0] = newVector;
    chip1_routers[0] = newVector;
    for (Integer x = 0; x < 2; x = x + 1) begin
        Location here = Location { x: fromInteger(chip_stride + x), y: 0 };
        let t <- (x % 2 == 0)
            ? mkHybridSystemTransport(here)
            : mkHybridSystemTransportBypass(here);
        chip1_nodes[0][x] = t;
        chip1_routers[0][x] = t.fabric;
    end
    let chip1_edges <- mkHybridVCMeshConnections(chip1_routers);

    // Production upper routers (one per chip)
    let upper_setup0 <- mkHybridSystemUpperSetup(loc0);
    let upper_router0 <- mkHybridUpperVCNodeWithSetup(loc0, upper_setup0);
    let upper_edges0 <- mkHybridUpperMeshSingle(upper_router0);

    let upper_setup1 <- mkHybridSystemUpperSetup(loc1);
    let upper_router1 <- mkHybridUpperVCNodeWithSetup(loc1, upper_setup1);
    let upper_edges1 <- mkHybridUpperMeshSingle(upper_router1);

    // Tie off unused local-endpoint permissions on upper routers
    rule tie_upper_local_perms;
        upper_router0.data.destination_ready(0);
        upper_router1.data.destination_ready(0);
        for (Integer c = 0; c < 3; c = c + 1) begin
            upper_router0.endpoint_permissions[c].put(0);
            upper_router1.endpoint_permissions[c].put(0);
        end
    endrule

    // Registered gateway links (local mesh <-> upper router) and inter-chip package link
    mkRegisteredChipletLink(chip0_edges.gateway, upper_edges0.gateway);
    mkRegisteredChipletLink(chip1_edges.gateway, upper_edges1.gateway);
    mkRegisteredChipletLink(upper_edges0.right[0], upper_edges1.left[0]);

    // Four benchmark settings (0..3)
    Vector#(4, PerfCase) cases = newVector;
    // (0) Same chip, self-loopback
    cases[0] = PerfCase { src_chip: 0, src_lx: 1, src_ly: 0, dst_chip: 0, dst_lx: 1, dst_ly: 0, hops: 0 };
    // (1) Same chip, direct neighbor
    cases[1] = PerfCase { src_chip: 0, src_lx: 1, src_ly: 0, dst_chip: 0, dst_lx: 2, dst_ly: 0, hops: 1 };
    // (2) Same chip, distant grid (Manhattan distance 6: (0,1) -> (5,0); avoids (0,0) upper-router reserved coord)
    cases[2] = PerfCase { src_chip: 0, src_lx: 0, src_ly: 1, dst_chip: 0, dst_lx: 5, dst_ly: 0, hops: 6 };
    // (3) Cross-chip via hierarchical interconnect: Chip0(1,0) -> Chip1(1,0) [abs (7,0)]
    cases[3] = PerfCase { src_chip: 0, src_lx: 1, src_ly: 0, dst_chip: 1, dst_lx: 1, dst_ly: 0, hops: 5 };

    function Location absLoc(UInt#(4) chip, UInt#(4) lx, UInt#(4) ly);
        XLoc base_x = (chip == 0) ? 0 : fromInteger(chip_stride);
        return Location { x: base_x + zeroExtend(lx), y: zeroExtend(ly) };
    endfunction

    function HybridTransportNode#(HybridSystemSourceSlots) getNode(UInt#(4) chip, UInt#(4) lx, UInt#(4) ly);
        return (chip == 0) ? chip0_nodes[ly][lx] : chip1_nodes[0][lx];
    endfunction

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(4)) cur_case <- mkReg(0);
    Reg#(UInt#(4)) phase <- mkReg(0); // 0=open, 1=run, 2=wait_idle, 3=done
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) open_cc <- mkReg(0);
    Reg#(UInt#(32)) first_send_cc <- mkReg(0);
    Reg#(UInt#(32)) first_recv_cc <- mkReg(0);
    Reg#(UInt#(32)) last_recv_cc <- mkReg(0);
    Reg#(UInt#(32)) end_recv_cc <- mkReg(0);

    rule tick;
        cycle <= cycle + 1;
    endrule

    rule timeout (cycle == 200000);
        $display("FAIL private-link perf timeout at case=%0d phase=%0d sent=%0d recv=%0d",
            cur_case, phase, sent, received);
        $finish(1);
    endrule

    PerfCase c = cases[cur_case < 4 ? cur_case : 0];
    Location src_loc = absLoc(c.src_chip, c.src_lx, c.src_ly);
    Location dst_loc = absLoc(c.dst_chip, c.dst_lx, c.dst_ly);
    GlobalPortID cur_id = GlobalPortID {
        sid: StreamID { id: zeroExtend(cur_case) + 1, compute_type: ComputeType_CU },
        pid: 0
    };

    // Participating source nodes: Chip0(1,0), Chip0(0,1)
    Vector#(2, Tuple3#(UInt#(4), UInt#(4), UInt#(4))) src_coords = newVector;
    src_coords[0] = tuple3(0, 1, 0);
    src_coords[1] = tuple3(0, 0, 1);

    for (Integer i = 0; i < 2; i = i + 1) begin
        match {.sc, .sx, .sy} = src_coords[i];
        let snode = getNode(sc, sx, sy);
        rule drain_response;
            ChannelMessage cm = unpack(snode.sources[0].response.dataout);
            if (cm.body matches tagged Tag_Response .r) begin
                noAction;
            end else begin
                $display("FAIL unexpected response tag at src %0d", i);
                $finish(1);
            end
            snode.sources[0].response.ack;
        endrule
    end

    // Participating destination nodes: Chip0(1,0), Chip0(2,0), Chip0(5,0), Chip1(1,0)
    Vector#(4, Tuple3#(UInt#(4), UInt#(4), UInt#(4))) dst_coords = newVector;
    dst_coords[0] = tuple3(0, 1, 0);
    dst_coords[1] = tuple3(0, 2, 0);
    dst_coords[2] = tuple3(0, 5, 0);
    dst_coords[3] = tuple3(1, 1, 0);

    for (Integer i = 0; i < 4; i = i + 1) begin
        match {.dc, .dx, .dy} = dst_coords[i];
        let dnode = getNode(dc, dx, dy);
        Location dloc = absLoc(dc, dx, dy);
        rule answer_request;
            ChannelMessage cm = unpack(dnode.destinations[0].requests.dataout);
            if (cm.body matches tagged Tag_Request .r) begin
                let resp = ChannelMessage {
                    id: cm.id,
                    body: tagged Tag_Response ChannelMessageResponseType {
                        responder_location: dloc,
                        requester_port: r.requester_port
                    }
                };
                dnode.destinations[0].endpoint_response(r.location, pack(resp));
            end else begin
                $display("FAIL unexpected request tag at dst %0d", i);
                $finish(1);
            end
            dnode.destinations[0].requests.ack;
        endrule
    end

    rule do_open (phase == 0 && cur_case < 4);
        let snode = getNode(c.src_chip, c.src_lx, c.src_ly);
        snode.sources[0].open(dst_loc, cur_id, 1, zeroExtend(cur_case), False);
        open_cc <= cycle;
        sent <= 0;
        received <= 0;
        phase <= 1;
    endrule

    rule do_inject (phase == 1 && cur_case < 4 && sent < total_msgs);
        let snode = getNode(c.src_chip, c.src_lx, c.src_ly);
        ChannelMessage cm = ChannelMessage {
            id: cur_id,
            body: tagged Tag_Data tuple3(tagged Tag_Scalar unpack(truncate(pack(sent))), 0, 0)
        };
        if (sent == num_tiles) cm.body = tagged Tag_EndToken;
        snode.sources[0].put(pack(cm));
        if (sent == 0) first_send_cc <= cycle;
        sent <= sent + 1;
    endrule

    rule do_consume (phase == 1 && cur_case < 4 && received < total_msgs);
        let dnode = getNode(c.dst_chip, c.dst_lx, c.dst_ly);
        ChannelMessage cm = unpack(dnode.destinations[0].data_out.dataout);
        if (cm.id != cur_id) begin
            $display("FAIL case=%0d payload id mismatch", cur_case);
            $finish(1);
        end
        if (received == num_tiles) begin
            if (cm.body != tagged Tag_EndToken) begin
                $display("FAIL case=%0d expected EndToken at idx %0d", cur_case, received);
                $finish(1);
            end
            end_recv_cc <= cycle;
            phase <= 2;
        end else begin
            if (cm.body matches tagged Tag_Data {.d, .st, .tst}) begin
                if (d matches tagged Tag_Scalar .v) begin
                    if (pack(v) != truncate(pack(received))) begin
                        $display("FAIL case=%0d payload mismatch at idx %0d", cur_case, received);
                        $finish(1);
                    end
                end else begin
                    $display("FAIL case=%0d non-scalar data at idx %0d", cur_case, received);
                    $finish(1);
                end
            end else begin
                $display("FAIL case=%0d early EndToken at idx %0d", cur_case, received);
                $finish(1);
            end
            if (received == 0) first_recv_cc <= cycle;
            if (received == num_tiles - 1) last_recv_cc <= cycle;
        end
        received <= received + 1;
        dnode.destinations[0].data_out.ack;
    endrule

    rule do_report (phase == 2 && cur_case < 4 &&
                    getNode(c.src_chip, c.src_lx, c.src_ly).endpoints_idle &&
                    getNode(c.dst_chip, c.dst_lx, c.dst_ly).endpoints_idle);
        UInt#(32) setup_and_first_lat = first_recv_cc - open_cc;
        UInt#(32) data_lat = first_recv_cc - first_send_cc;
        UInt#(32) steady_span = last_recv_cc - first_recv_cc;
        UInt#(32) total_span = end_recv_cc - open_cc;
        $display("PRIVATELINK_PERF setting=%0d src=%0d,%0d dst=%0d,%0d hops=%0d tiles=%0d open_cc=%0d first_send_cc=%0d first_recv_cc=%0d last_recv_cc=%0d end_recv_cc=%0d setup_and_first_lat=%0d data_lat=%0d steady_span=%0d total_span=%0d",
            cur_case, src_loc.x, src_loc.y, dst_loc.x, dst_loc.y, c.hops, num_tiles,
            open_cc, first_send_cc, first_recv_cc, last_recv_cc, end_recv_cc,
            setup_and_first_lat, data_lat, steady_span, total_span);
        if (cur_case == 3) begin
            phase <= 3;
        end else begin
            cur_case <= cur_case + 1;
            phase <= 0;
        end
    endrule

    rule do_finish (phase == 3);
        $display("PASS mkPrivateLinkPerfTest");
        $finish(0);
    endrule
endmodule

endpackage
