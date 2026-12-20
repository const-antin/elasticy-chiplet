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

(* synthesize *)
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

    // Compile-time static node lookup (avoids O(N_nodes) runtime 4130-bit interface mux trees in bsc!)
    function Location staticAbsLoc(Integer chip, Integer lx, Integer ly);
        XLoc base_x = (chip == 0) ? 0 : fromInteger(chip_stride);
        return Location { x: base_x + fromInteger(lx), y: fromInteger(ly) };
    endfunction

    function HybridTransportNode#(HybridSystemSourceSlots) staticNode(Integer chip, Integer lx, Integer ly);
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

    // Participating source nodes: Chip0(1,0), Chip0(0,1)
    for (Integer i = 0; i < 2; i = i + 1) begin
        Integer sc = 0;
        Integer sx = (i == 0) ? 1 : 0;
        Integer sy = (i == 0) ? 0 : 1;
        let snode = staticNode(sc, sx, sy);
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
    for (Integer i = 0; i < 4; i = i + 1) begin
        Integer dc = (i == 3) ? 1 : 0;
        Integer dx = (i == 0) ? 1 : ((i == 1) ? 2 : ((i == 2) ? 5 : 1));
        Integer dy = 0;
        let dnode = staticNode(dc, dx, dy);
        Location dloc = staticAbsLoc(dc, dx, dy);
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

    // Four sequential benchmark settings (0..3), statically bound per case:
    //   (0) Same chip, self-loopback:      Chip0(1,0) -> Chip0(1,0), 0 hops
    //   (1) Same chip, direct neighbor:    Chip0(1,0) -> Chip0(2,0), 1 hop
    //   (2) Same chip, distant grid:       Chip0(0,1) -> Chip0(5,0), 6 hops
    //   (3) Cross-chip via upper router:   Chip0(1,0) -> Chip1(1,0), 5 hops
    for (Integer k = 0; k < 4; k = k + 1) begin
        Integer sc_k   = 0;
        Integer sx_k   = (k == 2) ? 0 : 1;
        Integer sy_k   = (k == 2) ? 1 : 0;
        Integer dc_k   = (k == 3) ? 1 : 0;
        Integer dx_k   = (k == 0) ? 1 : ((k == 1) ? 2 : ((k == 2) ? 5 : 1));
        Integer dy_k   = 0;
        Integer hops_k = (k == 0) ? 0 : ((k == 1) ? 1 : ((k == 2) ? 6 : 5));

        let snode_k = staticNode(sc_k, sx_k, sy_k);
        let dnode_k = staticNode(dc_k, dx_k, dy_k);
        Location src_loc_k = staticAbsLoc(sc_k, sx_k, sy_k);
        Location dst_loc_k = staticAbsLoc(dc_k, dx_k, dy_k);
        GlobalPortID id_k = GlobalPortID {
            sid: StreamID { id: fromInteger(k + 1), compute_type: ComputeType_CU },
            pid: 0
        };

        rule do_open (phase == 0 && cur_case == fromInteger(k));
            snode_k.sources[0].open(dst_loc_k, id_k, 1, fromInteger(k));
            open_cc <= cycle;
            sent <= 0;
            received <= 0;
            phase <= 1;
        endrule

        rule do_inject (phase == 1 && cur_case == fromInteger(k) && sent < total_msgs);
            ChannelMessage cm = ChannelMessage {
                id: id_k,
                body: tagged Tag_Data tuple3(tagged Tag_Scalar unpack(truncate(pack(sent))), 0, 0)
            };
            if (sent == num_tiles) cm.body = tagged Tag_EndToken;
            snode_k.sources[0].put(pack(cm));
            if (sent == 0) first_send_cc <= cycle;
            sent <= sent + 1;
        endrule

        rule do_consume (phase == 1 && cur_case == fromInteger(k) && received < total_msgs);
            ChannelMessage cm = unpack(dnode_k.destinations[0].data_out.dataout);
            if (cm.id != id_k) begin
                $display("FAIL case=%0d payload id mismatch", k);
                $finish(1);
            end
            if (received == num_tiles) begin
                if (cm.body != tagged Tag_EndToken) begin
                    $display("FAIL case=%0d expected EndToken at idx %0d", k, received);
                    $finish(1);
                end
                end_recv_cc <= cycle;
                phase <= 2;
            end else begin
                if (cm.body matches tagged Tag_Data {.d, .st, .tst}) begin
                    if (d matches tagged Tag_Scalar .v) begin
                        if (pack(v) != truncate(pack(received))) begin
                            $display("FAIL case=%0d payload mismatch at idx %0d", k, received);
                            $finish(1);
                        end
                    end else begin
                        $display("FAIL case=%0d non-scalar data at idx %0d", k, received);
                        $finish(1);
                    end
                end else begin
                    $display("FAIL case=%0d early EndToken at idx %0d", k, received);
                    $finish(1);
                end
                if (received == 0) first_recv_cc <= cycle;
                if (received == num_tiles - 1) last_recv_cc <= cycle;
            end
            received <= received + 1;
            dnode_k.destinations[0].data_out.ack;
        endrule

        rule do_report (phase == 2 && cur_case == fromInteger(k) &&
                        snode_k.endpoints_idle && dnode_k.endpoints_idle);
            UInt#(32) setup_and_first_lat = first_recv_cc - open_cc;
            UInt#(32) data_lat = first_recv_cc - first_send_cc;
            UInt#(32) steady_span = last_recv_cc - first_recv_cc;
            UInt#(32) total_span = end_recv_cc - open_cc;
            $display("PRIVATELINK_PERF setting=%0d src=%0d,%0d dst=%0d,%0d hops=%0d tiles=%0d open_cc=%0d first_send_cc=%0d first_recv_cc=%0d last_recv_cc=%0d end_recv_cc=%0d setup_and_first_lat=%0d data_lat=%0d steady_span=%0d total_span=%0d",
                k, src_loc_k.x, src_loc_k.y, dst_loc_k.x, dst_loc_k.y, fromInteger(hops_k), num_tiles,
                open_cc, first_send_cc, first_recv_cc, last_recv_cc, end_recv_cc,
                setup_and_first_lat, data_lat, steady_span, total_span);
            if (k == 3) begin
                phase <= 3;
            end else begin
                cur_case <= fromInteger(k + 1);
                phase <= 0;
            end
        endrule
    end

    rule do_finish (phase == 3);
        $display("PASS mkPrivateLinkPerfTest");
        $finish(0);
    endrule
endmodule

endpackage
