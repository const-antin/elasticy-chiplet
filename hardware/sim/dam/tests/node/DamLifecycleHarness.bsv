package DamLifecycleHarness;
import Vector::*;
import RWire::*;
import FIFOF::*;
import GetPut::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCSetup::*;
import HybridVCNode::*;
import HybridVCMesh::*;
import HybridVCSourceEndpoint::*;
import HybridVCDestinationEndpoint::*;
import HybridVCTransportNode::*;
import DamNodeProtocol::*;
import DamHybridEdge::*;

// Keep the source-slot bound at the eight physical source ports represented by
// this two-router topology.  These boundaries also keep BSC elaboration small.
(* synthesize *)
module mkDamLifecycleSetup#(Location here)(HybridSetupNode#(8));
    let setup <- mkHybridSetupNode(here);
    return setup;
endmodule

(* synthesize *)
module mkDamLifecycleSource#(Location here, PortID port)(HybridSourceEndpoint);
    let source <- mkHybridSourceEndpoint(here, port);
    return source;
endmodule

(* synthesize *)
module mkDamLifecycleDestination#(Location here, PortID port)(HybridDestinationEndpoint#(8));
    let destination <- mkHybridDestinationEndpoint(here, port, 14);
    return destination;
endmodule

// Focused two-worker lifecycle test.  It is deliberately not a complete N2
// chiplet: the actual routers are the adjacent boundary coordinates (4,0) and
// (5,0), connected only through production physical east port 6 / west port 0.
(* synthesize *)
module mkDamLifecycleHarness(Empty);
    Location initial_location = Location{x:4, y:0};
    let setup <- mkDamLifecycleSetup(initial_location);
    HybridVCNode#(8) router <- mkHybridVCNodeWithSetup(initial_location, setup);
    Vector#(4, HybridSourceEndpoint) sources = newVector;
    Vector#(4, HybridDestinationEndpoint#(8)) destinations = newVector;
    for (Integer p = 0; p < 4; p = p + 1) begin
        sources[p] <- mkDamLifecycleSource(initial_location, fromInteger(p));
        destinations[p] <- mkDamLifecycleDestination(initial_location, fromInteger(p));
    end
    HybridTransportNode#(8) node <- mkHybridTransportNodeWithEndpoints(router, sources, destinations);
    Vector#(1, Vector#(1, HybridVCNode#(8))) singleton = newVector;
    singleton[0] = newVector;
    singleton[0][0] = router;
    let mesh <- mkHybridVCMeshConnections(singleton);

    RWire#(Bit#(2112)) frame <- mkRWire;
    DamEdgeReport west <- mkDamHybridEdge(0, mesh.left[0], frame);
    DamEdgeReport east <- mkDamHybridEdge(6, mesh.right[0], frame);
    RWire#(Bit#(32)) status_snapshot <- mkRWire;
    Reg#(Bit#(64)) cycle <- mkReg(0);
    Reg#(Bool) is_source <- mkReg(False);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Bool) local_done_logged <- mkReg(False);
    PulseWire located <- mkPulseWire;
    PulseWire start_ack <- mkPulseWire;

    Vector#(4, Reg#(Bool)) opened <- replicateM(mkReg(False));
    Vector#(4, Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(8))) responses <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(8))) requests <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(8))) ends <- replicateM(mkReg(0));
    Reg#(UInt#(32)) tail_first <- mkReg(0);

    rule begin_cycle;
        let command <- damBegin;
        frame.wset(command);
    endrule
    Bit#(2112) command = fromMaybe(0, frame.wget);

    rule locate (isValid(frame.wget) && command[31:0] == 4);
        let xy <- node_location;
        Bool left = xy[31:0] == 0 && xy[63:32] == 0;
        Bool right = xy[31:0] == 5 && xy[63:32] == 0;
        if (!left && !right) begin
            $display("FATAL lifecycle unexpected runtime location x=%0d y=%0d", xy[31:0], xy[63:32]);
            $finish(1);
        end
        Location here = Location{x:left ? 4 : 5, y:0};
        node.set_location(here);
        is_source <= left;
        located.send;
        $display("LIFECYCLE_LOCATION runtime_x=%0d runtime_y=0 router_x=%0d router_y=0", xy[31:0], here.x);
        $display("LIFECYCLE_CAPACITY private_banks=3 data_vcs=4 control_classes=3 control_depth=2 physical_ports=22 lanes=110");
    endrule

    rule start (isValid(frame.wget) && command[31:0] == 2);
        started <= True;
        start_ack.send;
        $display("LIFECYCLE_START role=%s cycle=%0d", is_source ? "source" : "destination", cycle);
    endrule

    // Three independent requests acquire the three west-input private banks.
    // Stream 3 opens only after that setup has had a deterministic settling
    // interval, and therefore initially uses the real E2E fallback path.
    for (Integer p = 0; p < 4; p = p + 1) begin
        Integer target = (p + 1) % 4;
        rule open_stream (started && is_source && !opened[p] &&
                          (p < 3 ? cycle >= 32 : cycle >= 160));
            node.sources[p].open(Location{x:5, y:0},
                GlobalPortID{sid:unpack(1), pid:fromInteger(target)},
                fromInteger(40 + p), fromInteger(p));
            opened[p] <= True;
            $display("LIFECYCLE_OPEN stream=%0d target_port=%0d cycle=%0d", p, target, cycle);
        endrule

        rule source_response (is_source);
            ChannelMessage cm = unpack(node.sources[p].response.dataout);
            if (responses[p] != 0) begin
                $display("FATAL lifecycle repeated source response stream=%0d", p);
                $finish(1);
            end
            if (cm.id.pid != fromInteger(target)) begin
                $display("FATAL lifecycle response target identity stream=%0d", p);
                $finish(1);
            end
            if (cm.body matches tagged Tag_Response .r) begin
                if (r.requester_port != fromInteger(p) ||
                    r.responder_location != Location{x:5, y:0}) begin
                    $display("FATAL lifecycle response identity stream=%0d", p);
                    $finish(1);
                end
            end else begin
                $display("FATAL lifecycle response tag stream=%0d", p);
                $finish(1);
            end
            node.sources[p].response.ack;
            responses[p] <= responses[p] + 1;
            $display("LIFECYCLE_SOURCE_RESPONSE stream=%0d cycle=%0d", p, cycle);
        endrule

        // Streams 0..2 retain their reservations by withholding their one
        // outer end until well after stream 3 has delivered E2E traffic.
        rule inject_short_data (started && is_source && p < 3 && sent[p] < 8);
            ChannelMessage cm = ChannelMessage{
                id:GlobalPortID{sid:unpack(1), pid:fromInteger(target)},
                body:tagged Tag_Data tuple3(tagged Tag_Scalar unpack(truncate(pack(sent[p]))), ?, ?)};
            node.sources[p].put(pack(cm));
            $display("LIFECYCLE_INJECT stream=%0d sequence=%0d kind=data cycle=%0d", p, sent[p], cycle);
            sent[p] <= sent[p] + 1;
        endrule

        rule close_short_stream (started && is_source && p < 3 && sent[p] == 8 && cycle >= 480);
            ChannelMessage cm = ChannelMessage{
                id:GlobalPortID{sid:unpack(1), pid:fromInteger(target)},
                body:tagged Tag_EndToken};
            node.sources[p].put(pack(cm));
            $display("LIFECYCLE_INJECT stream=%0d sequence=8 kind=end cycle=%0d", p, cycle);
            sent[p] <= 9;
        endrule

        // 544 numbered data payloads plus exactly one outer end.  The final 32
        // numbered payloads (512..543) form the measured private steady tail.
        rule inject_long_stream (started && is_source && p == 3 && sent[p] < 545);
            ChannelMessage cm = ChannelMessage{
                id:GlobalPortID{sid:unpack(1), pid:fromInteger(target)},
                body:tagged Tag_Data tuple3(tagged Tag_Scalar unpack(truncate(pack(sent[p]))), ?, ?)};
            if (sent[p] == 544) cm.body = tagged Tag_EndToken;
            node.sources[p].put(pack(cm));
            $display("LIFECYCLE_INJECT stream=3 sequence=%0d kind=%s cycle=%0d",
                sent[p], sent[p] == 544 ? "end" : "data", cycle);
            sent[p] <= sent[p] + 1;
        endrule

        rule destination_request (!is_source);
            ChannelMessage cm = unpack(node.destinations[target].requests.dataout);
            if (requests[target] != 0) begin
                $display("FATAL lifecycle promotion repeated original request stream=%0d", p);
                $finish(1);
            end
            if (cm.id != GlobalPortID{sid:unpack(1), pid:fromInteger(target)}) begin
                $display("FATAL lifecycle request eject identity stream=%0d", p);
                $finish(1);
            end
            if (cm.body matches tagged Tag_Request .r) begin
                if (r.location != Location{x:4, y:0} ||
                    r.target_location != Location{x:5, y:0} ||
                    r.requester_port != fromInteger(p) || r.ctr != fromInteger(40 + p)) begin
                    $display("FATAL lifecycle original request identity stream=%0d", p);
                    $finish(1);
                end
                ChannelMessage reply = ChannelMessage{id:cm.id,
                    body:tagged Tag_Response ChannelMessageResponseType{
                        responder_location:Location{x:5, y:0}, requester_port:r.requester_port}};
                node.destinations[target].endpoint_response(r.location, pack(reply));
            end else begin
                $display("FATAL lifecycle original request tag stream=%0d", p);
                $finish(1);
            end
            node.destinations[target].requests.ack;
            requests[target] <= requests[target] + 1;
            $display("LIFECYCLE_REQUEST stream=%0d target_port=%0d count=1 cycle=%0d", p, target, cycle);
        endrule

        Integer total = p == 3 ? 545 : 9;
        // A finite fallback-consumer stall precedes the release/promotion.  It
        // exercises ordered buffered drain without sharing state with source.
        rule consume (!is_source && received[target] < fromInteger(total) &&
                      !(p == 3 && cycle >= 300 && cycle < 340));
            ChannelMessage cm = unpack(node.destinations[target].data_out.dataout);
            if (received[target] == fromInteger(total - 1)) begin
                if (cm.body != tagged Tag_EndToken) begin
                    $display("FATAL lifecycle missing outer end stream=%0d", p);
                    $finish(1);
                end
                if (ends[target] != 0) begin
                    $display("FATAL lifecycle duplicate outer end stream=%0d", p);
                    $finish(1);
                end
                ends[target] <= ends[target] + 1;
                $display("LIFECYCLE_RECEIVE stream=%0d sequence=%0d kind=end cycle=%0d", p, received[target], cycle);
            end else if (cm.body matches tagged Tag_Data {.d, .a, .b}) begin
                if (d matches tagged Tag_Scalar .value) begin
                    if (pack(value) != truncate(pack(received[target]))) begin
                        $display("FATAL lifecycle payload order stream=%0d expected=%0d", p, received[target]);
                        $finish(1);
                    end
                end else begin
                    $display("FATAL lifecycle scalar tag stream=%0d", p);
                    $finish(1);
                end
                if (p == 3 && received[target] == 512) tail_first <= truncate(cycle);
                if (p == 3 && received[target] > 512 && received[target] <= 543 &&
                    truncate(cycle) - tail_first != received[target] - 512) begin
                    $display("FATAL lifecycle promoted tail gap sequence=%0d span=%0d",
                        received[target], truncate(cycle) - tail_first);
                    $finish(1);
                end
                $display("LIFECYCLE_RECEIVE stream=%0d sequence=%0d kind=data cycle=%0d", p, received[target], cycle);
            end else begin
                $display("FATAL lifecycle early end or payload tag stream=%0d", p);
                $finish(1);
            end
            node.destinations[target].data_out.ack;
            received[target] <= received[target] + 1;
        endrule
    end

    Bool source_complete = True;
    Bool destination_complete = True;
    for (Integer p = 0; p < 4; p = p + 1) begin
        Integer target = (p + 1) % 4;
        source_complete = source_complete && sent[p] == (p == 3 ? 545 : 9) && responses[p] == 1;
        destination_complete = destination_complete && received[target] == (p == 3 ? 545 : 9) &&
            requests[target] == 1 && ends[target] == 1;
    end
    Bool local_complete = node.endpoints_idle && (is_source ? source_complete : destination_complete);

    rule report_destination (started && !is_source && destination_complete && node.endpoints_idle && !local_done_logged);
        for (Integer p = 0; p < 4; p = p + 1) begin
            Integer target = (p + 1) % 4;
            let stats = node.delivered(fromInteger(target));
            if (stats.private_tokens + stats.e2e_tokens != fromInteger(p == 3 ? 545 : 9)) begin
                $display("FATAL lifecycle delivery accounting stream=%0d private=%0d e2e=%0d", p,
                    stats.private_tokens, stats.e2e_tokens);
                $finish(1);
            end
            if (p < 3 && (stats.private_tokens != 9 || stats.e2e_tokens != 0)) begin
                $display("FATAL lifecycle initial private stream mode stream=%0d private=%0d e2e=%0d", p,
                    stats.private_tokens, stats.e2e_tokens);
                $finish(1);
            end
            if (p == 3 && (stats.e2e_tokens == 0 || stats.private_tokens < 33)) begin
                $display("FATAL lifecycle missing E2E then private data e2e=%0d private=%0d",
                    stats.e2e_tokens, stats.private_tokens);
                $finish(1);
            end
            $display("LIFECYCLE_STREAM stream=%0d e2e=%0d private=%0d requests=1 received=%0d ends=1",
                p, stats.e2e_tokens, stats.private_tokens, p == 3 ? 545 : 9);
        end
        $display("LIFECYCLE_TAIL stream=3 first=512 last=543 count=32 span=%0d", truncate(cycle) - tail_first);
        $display("LIFECYCLE_LOCAL_DONE role=destination endpoints_idle=1 cycle=%0d", cycle);
        local_done_logged <= True;
    endrule

    rule report_source (started && is_source && source_complete && node.endpoints_idle && !local_done_logged);
        $display("LIFECYCLE_LOCAL_DONE role=source endpoints_idle=1 cycle=%0d", cycle);
        local_done_logged <= True;
    endrule

    rule snapshot;
        Bit#(32) status = 1;
        status[1] = pack(started && local_complete);
        status[2] = pack(started && (!local_complete || west.active || east.active));
        status_snapshot.wset(status);
    endrule

    rule end_cycle (isValid(frame.wget) && isValid(status_snapshot.wget));
        Bit#(1024) rx = 0;
        Bit#(1024) tx = 0;
        for (Integer plane = 0; plane < 5; plane = plane + 1) begin
            rx[plane * 22] = west.received[plane];
            tx[plane * 22] = west.sent[plane];
            rx[plane * 22 + 6] = east.received[plane];
            tx[plane * 22 + 6] = east.sent[plane];
        end
        Bit#(32) status = fromMaybe(0, status_snapshot.wget);
        if (rx != 0 || tx != 0) status[2] = 1;
        if (located) status = 32;
        if (start_ack) status[4] = 1;
        node_end(cycle, status, rx, tx);
        cycle <= cycle + 1;
    endrule
endmodule
endpackage
