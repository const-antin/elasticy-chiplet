package VCTransportProbe;

import FIFOF::*;
import Vector::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;
import VCInterconnect::*;

typedef 32 PROBE_COUNT;

// Keep all construction in these two helpers: when VCFlit grows source_port,
// this fixture needs only one initializer update.
function ChannelMessageBits numbered_message(UInt#(32) stream, UInt#(32) index);
    Tile payload = extend(pack(stream * 1000 + index));
    ChannelMessage message = ChannelMessage {
        body: tagged Tag_Data tuple3(tagged Tag_Tile payload, 0, 0),
        id: GlobalPortID {
            sid: StreamID { id: truncate(stream), compute_type: ComputeType_CU },
            pid: truncate(stream)
        }
    };
    return pack(message);
endfunction

function VCFlit#(ChannelMessageBits) numbered_flit(
    VCID vc, XLoc source_x, YLoc source_y, XLoc target_x, YLoc target_y,
    UInt#(32) stream, UInt#(32) index);
    return VCFlit {
        vc: vc,
        source_port: unpack(zeroExtend(vc)),
        eject_port: truncate(stream),
        src_x: source_x,
        src_y: source_y,
        x: target_x,
        y: target_y,
        data: numbered_message(stream, index)
    };
endfunction

(* synthesize *)
module mkVCTransportProbe(Empty);
    VCRouterIfc#(ChannelMessageBits, 4) router <- mkVCRouter4(4, 4);

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Vector#(8, Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(8, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(8, Reg#(UInt#(32))) first_cycle <- replicateM(mkReg(0));
    Vector#(8, Reg#(UInt#(32))) last_cycle <- replicateM(mkReg(0));

    rule tick;
        cycle <= cycle + 1;
    endrule

    rule timeout if (cycle > 1000);
        $display("TIMEOUT vc transport phase=%0d", phase);
        $finish(1);
    endrule

    function Action observe(Integer slot, UInt#(32) stream,
                            VCFlit#(ChannelMessageBits) flit);
        action
            ChannelMessage message = unpack(flit.data);
            UInt#(32) expected = stream * 1000 + received[slot];
            Bool valid = False;
            UInt#(32) actual = 0;
            if (message.body matches tagged Tag_Data {.data, .stop, .tile_stop}) begin
                if (data matches tagged Tag_Tile .tile) begin
                    actual = unpack(truncate(tile));
                    valid = True;
                end
            end
            if (!valid || actual != expected) begin
                $display("FAIL payload mismatch stream=%0d index=%0d expected=%0d actual=%0d valid=%0d",
                         stream, received[slot], expected, actual, valid);
                $finish(1);
            end
            if (received[slot] == 0)
                first_cycle[slot] <= cycle;
            last_cycle[slot] <= cycle;
            received[slot] <= received[slot] + 1;
        endaction
    endfunction

    // Phase 0: four mesh ingress directions continuously drive four compatible
    // (different) egress directions.  No output is intentionally contended.
    rule send_from_top if (phase == 0 && sent[0] < fromInteger(valueOf(PROBE_COUNT)));
        router.put_top_a(numbered_flit(0, 4, 3, 4, 5, 0, sent[0]));
        sent[0] <= sent[0] + 1;
    endrule
    rule send_from_bottom if (phase == 0 && sent[1] < fromInteger(valueOf(PROBE_COUNT)));
        router.put_bottom_a(numbered_flit(1, 4, 5, 4, 3, 1, sent[1]));
        sent[1] <= sent[1] + 1;
    endrule
    rule send_from_left if (phase == 0 && sent[2] < fromInteger(valueOf(PROBE_COUNT)));
        router.put_left_a(numbered_flit(2, 3, 4, 5, 4, 2, sent[2]));
        sent[2] <= sent[2] + 1;
    endrule
    rule send_from_right if (phase == 0 && sent[3] < fromInteger(valueOf(PROBE_COUNT)));
        router.put_right_a(numbered_flit(3, 5, 4, 3, 4, 3, sent[3]));
        sent[3] <= sent[3] + 1;
    endrule

    // Phase 1: all four local ports inject together, again using compatible
    // N/S/W/E routes rather than contending for one outgoing lane.
    rule send_local_0 if (phase == 1 && sent[4] < fromInteger(valueOf(PROBE_COUNT)));
        router.ext_in[0].enq(numbered_flit(0, 4, 4, 4, 3, 4, sent[4]));
        sent[4] <= sent[4] + 1;
    endrule
    rule send_local_1 if (phase == 1 && sent[5] < fromInteger(valueOf(PROBE_COUNT)));
        router.ext_in[1].enq(numbered_flit(1, 4, 4, 4, 5, 5, sent[5]));
        sent[5] <= sent[5] + 1;
    endrule
    rule send_local_2 if (phase == 1 && sent[6] < fromInteger(valueOf(PROBE_COUNT)));
        router.ext_in[2].enq(numbered_flit(2, 4, 4, 3, 4, 6, sent[6]));
        sent[6] <= sent[6] + 1;
    endrule
    rule send_local_3 if (phase == 1 && sent[7] < fromInteger(valueOf(PROBE_COUNT)));
        router.ext_in[3].enq(numbered_flit(3, 4, 4, 5, 4, 7, sent[7]));
        sent[7] <= sent[7] + 1;
    endrule

    rule drain_top;
        let flit = router.out_top_0.dataout();
        router.out_top_0.ack();
        if (phase == 0) observe(1, 1, flit);
        else if (phase == 1) observe(4, 4, flit);
        else begin $display("FAIL unexpected top output after measurement"); $finish(1); end
    endrule
    rule drain_bottom;
        let flit = router.out_bottom_0.dataout();
        router.out_bottom_0.ack();
        if (phase == 0) observe(0, 0, flit);
        else if (phase == 1) observe(5, 5, flit);
        else begin $display("FAIL unexpected bottom output after measurement"); $finish(1); end
    endrule
    rule drain_left;
        let flit = router.out_left_0.dataout();
        router.out_left_0.ack();
        if (phase == 0) observe(3, 3, flit);
        else if (phase == 1) observe(6, 6, flit);
        else begin $display("FAIL unexpected left output after measurement"); $finish(1); end
    endrule
    rule drain_right;
        let flit = router.out_right_0.dataout();
        router.out_right_0.ack();
        if (phase == 0) observe(2, 2, flit);
        else if (phase == 1) observe(7, 7, flit);
        else begin $display("FAIL unexpected right output after measurement"); $finish(1); end
    endrule

    rule directional_verdict if (phase == 0 &&
        received[0] == fromInteger(valueOf(PROBE_COUNT)) &&
        received[1] == fromInteger(valueOf(PROBE_COUNT)) &&
        received[2] == fromInteger(valueOf(PROBE_COUNT)) &&
        received[3] == fromInteger(valueOf(PROBE_COUNT)));
        Bool continuous = True;
        for (Integer i = 0; i < 4; i = i + 1)
            continuous = continuous &&
                (last_cycle[i] - first_cycle[i] == fromInteger(valueOf(PROBE_COUNT) - 1));
        if (!continuous) begin
            $display("FAIL router directional span N=%0d S=%0d W=%0d E=%0d expected=%0d",
                last_cycle[1] - first_cycle[1], last_cycle[0] - first_cycle[0],
                last_cycle[3] - first_cycle[3], last_cycle[2] - first_cycle[2],
                valueOf(PROBE_COUNT) - 1);
            $finish(1);
        end
        $display("PASS router directional continuous count=%0d span=%0d",
                 valueOf(PROBE_COUNT), valueOf(PROBE_COUNT) - 1);
        phase <= 1;
    endrule

    rule local_verdict if (phase == 1 &&
        received[4] == fromInteger(valueOf(PROBE_COUNT)) &&
        received[5] == fromInteger(valueOf(PROBE_COUNT)) &&
        received[6] == fromInteger(valueOf(PROBE_COUNT)) &&
        received[7] == fromInteger(valueOf(PROBE_COUNT)));
        Bool continuous = True;
        for (Integer i = 4; i < 8; i = i + 1)
            continuous = continuous &&
                (last_cycle[i] - first_cycle[i] == fromInteger(valueOf(PROBE_COUNT) - 1));
        if (!continuous) begin
            $display("FAIL router local span p0=%0d p1=%0d p2=%0d p3=%0d expected=%0d",
                last_cycle[4] - first_cycle[4], last_cycle[5] - first_cycle[5],
                last_cycle[6] - first_cycle[6], last_cycle[7] - first_cycle[7],
                valueOf(PROBE_COUNT) - 1);
            $finish(1);
        end
        $display("PASS router local continuous count=%0d span=%0d",
                 valueOf(PROBE_COUNT), valueOf(PROBE_COUNT) - 1);
        $display("PASS vc router transport");
        phase <= 2;
        $finish(0);
    endrule
endmodule

endpackage
