package VCInterconnectThroughputTest;

import FIFOF::*;
import Vector::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;
import VCInterconnect::*;

typedef 3 TEST_WIDTH;
typedef 1 TEST_HEIGHT;
typedef 4 TEST_PORTS;
typedef 4 TEST_CREDITS;

typedef 32 NUM_TILES;

(* synthesize *)
module mkVCInterconnectThroughputTest(Empty);
    VCInterconnectIfc#(TEST_WIDTH, TEST_HEIGHT, TEST_PORTS) ic <- mkVCInterconnect(valueOf(TEST_CREDITS), 0, 0);

    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(UInt#(32)) inject_count <- mkReg(0);
    Reg#(UInt#(32)) recv_count <- mkReg(0);
    Reg#(UInt#(32)) first_recv_cc <- mkReg(0);
    Reg#(UInt#(32)) last_recv_cc <- mkReg(0);
    Reg#(Bool) started <- mkReg(False);

    rule tick;
        cc <= cc + 1;
    endrule

    rule timeout if (cc > 500);
        $display("TIMEOUT at CC %0d: injected=%0d received=%0d", cc, inject_count, recv_count);
        $finish(1);
    endrule

    function ChannelMessageBits numbered_message(UInt#(32) index);
        Tile payload = extend(pack(index));
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile payload, 0, 0),
            id: GlobalPortID {
                sid: StreamID { id: 23, compute_type: ComputeType_CU },
                pid: 0
            }
        });
    endfunction

    // Source (2,0) and destination (1,0) are both non-corner endpoints.  This
    // deliberately exceeds the four-credit window to prove credit recycling.
    rule inject if (cc >= 5 && inject_count < fromInteger(valueOf(NUM_TILES)));
        XLoc dst_x = 1;
        YLoc dst_y = 0;
        ChannelMessageBits payload = numbered_message(inject_count);
        DataWithTarget dt = DataWithTarget { x: dst_x, y: dst_y, data: payload };
        ic.recv[0][2][0].datain(dt);
    endrule

    rule inject_ack if (cc >= 5 && inject_count < fromInteger(valueOf(NUM_TILES)));
        if (ic.recv[0][2][0].accept()) begin
            inject_count <= inject_count + 1;
            $display("[CC %0d] INJECT tile %0d", cc, inject_count);
        end
    endrule

    // Drain at non-corner destination (1,0) port 0 as fast as possible.
    rule drain;
        let bits = ic.get[0][1][0].dataout();
        ic.get[0][1][0].ack();
        ChannelMessage message = unpack(bits);
        Bool valid = False;
        UInt#(32) actual = 0;
        if (message.body matches tagged Tag_Data {.data, .stop, .tile_stop}) begin
            if (data matches tagged Tag_Tile .tile) begin
                actual = unpack(truncate(tile));
                valid = True;
            end
        end
        if (!valid || actual != recv_count) begin
            $display("FAIL payload mismatch index=%0d actual=%0d valid=%0d", recv_count, actual, valid);
            $finish(1);
        end
        recv_count <= recv_count + 1;
        last_recv_cc <= cc;
        if (!started) begin
            first_recv_cc <= cc;
            started <= True;
        end
        $display("[CC %0d] RECV tile %0d", cc, recv_count);
    endrule

    rule done if (recv_count >= fromInteger(valueOf(NUM_TILES)));
        UInt#(32) span = last_recv_cc - first_recv_cc;
        $display("===================================");
        $display("DONE: received %0d numbered tiles", recv_count);
        $display("  first recv CC: %0d", first_recv_cc);
        $display("  last  recv CC: %0d", last_recv_cc);
        $display("  span: %0d cycles for %0d tiles", span, recv_count);
        $display("MEASURE non-corner credit window: %0d intervals / %0d cycles", recv_count - 1, span);
        $display("MEASURE is window-limited; not a full-rate proof");
        $display("PASS non-corner credit window count=%0d credits=%0d span=%0d",
                 recv_count, valueOf(TEST_CREDITS), span);
        $display("===================================");
        $finish(0);
    endrule
endmodule

endpackage
