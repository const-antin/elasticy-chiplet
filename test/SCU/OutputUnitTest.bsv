import OutputUnit::*;
import StmtFSM::*;
import TestBase::*;
import Types::*;
import Parameters::*;
import FShow::*;

`include "src/SCU/OutputUnit.bsv"

module mkOutputUnitTest (Test);
    OutputUnit_IFC unit <- mkOutputUnit;

    Reg#(Bool) send_input_one <- mkReg(False);

    GlobalPortID t0 = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 };
    GlobalPortID t1 = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 };
    StreamID sid0 = StreamID { id: 0, compute_type: ComputeType_MU };
    StreamID sid1 = StreamID { id: 1, compute_type: ComputeType_MU };

    ChannelMessage input_one = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Scalar 0, 0, 0, 0),
        id: t0,
        ctr: 0
    };

    ChannelMessage end_token_msg = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Scalar 0, 0, 0, 1),
        id: t0,
        ctr: 0
    };

    Reg#(Tuple2#(ChannelMessageBits, Bool)) cur_msg <- mkRegU;

    rule send_input_one_r if (send_input_one);
        unit.recv.datain(cur_msg);
    endrule

    rule ack_input_one if (send_input_one &&& unit.recv.accept());
        send_input_one <= False;
    endrule

    mkAutoFSM(
        seq
            `DEBUG_OUTPUTUNIT_DISPLAY(("Starting simulation!"));

            // Reconfigure with valid target
            unit.reconfigure(sid0, tagged Valid t0);
            `DEBUG_OUTPUTUNIT_DISPLAY(("Reconfigured to t0"));

            // Send regular data
            par
                seq
                    action
                        cur_msg <= tuple2(pack(input_one), False);
                        send_input_one <= True;
                    endaction
                    while (send_input_one) noAction;
                endseq
                action
                    let x = unit.send.dataout;
                    unit.send.ack();
                    `DEBUG_OUTPUTUNIT_DISPLAY(("Received data: ", fshow(x)));
                endaction
            endpar

            // Connection should still be open
            action
                if (!unit.has_open_connection()) begin
                    $display("FAIL: connection should be open");
                    test_failure();
                end
            endaction

            // Send end token
            par
                seq
                    action
                        cur_msg <= tuple2(pack(end_token_msg), False);
                        send_input_one <= True;
                    endaction
                    while (send_input_one) noAction;
                endseq
                action
                    let x = unit.send.dataout;
                    unit.send.ack();
                    `DEBUG_OUTPUTUNIT_DISPLAY(("Received end token: ", fshow(x)));
                endaction
            endpar

            noAction;

            // Connection should be closed now
            action
                if (unit.has_open_connection()) begin
                    $display("FAIL: connection should be closed after end token");
                    test_failure();
                end
            endaction

            // Reconfigure again — should succeed
            unit.reconfigure(sid1, tagged Valid t1);
            `DEBUG_OUTPUTUNIT_DISPLAY(("Reconfigured to t1 after end token"));

            action
                if (!unit.has_open_connection()) begin
                    $display("FAIL: connection should be open after second reconfigure");
                    test_failure();
                end
            endaction

            $display("OutputUnit test PASSED");
            test_success();
        endseq
    );
endmodule

module mkOutputUnitStaysIdleTest (Test);
    OutputUnit_IFC unit <- mkOutputUnit;

    Reg#(UInt#(32)) ctr <- mkReg(0);

    rule count;
        ctr <= ctr + 1;
    endrule

    rule get_if_open;
        if (unit.has_open_connection()) begin
            `DEBUG_OUTPUTUNIT_DISPLAY(("ERROR: Output unit has open connection when it shouldn't"));
            test_failure();
        end else begin
            `DEBUG_OUTPUTUNIT_DISPLAY(("SUCCESS: Output unit has no open connection"));
            test_success();
        end
    endrule
endmodule
