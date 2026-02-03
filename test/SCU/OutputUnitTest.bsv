import OutputUnit::*;
import StmtFSM::*;
import TestBase::*;

`include "src/SCU/OutputUnit.bsv"

module mkOutputUnitTest (Test);
    OutputUnit_IFC unit <- mkOutputUnit;

    Reg#(Bool) send_input_one <- mkReg(False);

    ChannelMessage input_one = ChannelMessage {body: unpack(0), id: GlobalPortID {sid: unpack(0)}};

    rule send_input_one_r if (send_input_one);
        unit.recv.datain(tuple2(input_one, True));
    endrule

    rule ack_input_one if (send_input_one &&& unit.recv.accept());
        send_input_one <= False;
    endrule

    mkAutoFSM(
        seq 
            `DEBUG_OUTPUTUNIT_DISPLAY(("Starting simulation!"));
            action 
                let x <- unit.reconfigure(unpack(0), tagged Valid unpack(1), 0);
                `DEBUG_OUTPUTUNIT_DISPLAY(("Reconfigured: ", fshow(x)));
            endaction
            par 
                seq 
                    action 
                        send_input_one <= True;
                        `DEBUG_OUTPUTUNIT_DISPLAY(("Sending input one"));
                    endaction 
                    while (send_input_one) noAction;
                    `DEBUG_OUTPUTUNIT_DISPLAY(("Input one sent"));
                endseq 
                action 
                    let x = unit.send.dataout;
                    `DEBUG_OUTPUTUNIT_DISPLAY(("Received input one: ", fshow(x)));
                    unit.send.ack();
                endaction 
            endpar 
            action 
                `DEBUG_OUTPUTUNIT_DISPLAY(("Attaching second input"));
                send_input_one <= True;
            endaction 
            noAction();
            noAction();
            action 
                `DEBUG_OUTPUTUNIT_DISPLAY(("Reconfiguring"));
                let x <- unit.reconfigure(unpack(1), tagged Valid unpack(2), 0);
                `DEBUG_OUTPUTUNIT_DISPLAY(("Output was full? Expected: True, Received: ", fshow(!x)));
            endaction 
            action 
                let x = unit.send.dataout;
                unit.send.ack();
                `DEBUG_OUTPUTUNIT_DISPLAY(("Expecting unblock token. Received: ", fshow(x)));
            endaction 
            action 
                let x = unit.send.dataout;
                unit.send.ack();
                `DEBUG_OUTPUTUNIT_DISPLAY(("Expecting data. Received: ", fshow(x)));
            endaction 
        endseq 
    );
endmodule 

module mkOutputUnitStaysIdleTest (Test);
    OutputUnit_IFC unit <- mkOutputUnit;

    Reg#(UInt#(32)) ctr <- mkReg(0);

    rule count;
        ctr <= ctr + 1;
    endrule

    rule get_if_blocked;
        if (unit.blocked()) begin
            `DEBUG_OUTPUTUNIT_DISPLAY(("ERROR: Output unit is blocked"));
            test_failure();
        end else begin
            `DEBUG_OUTPUTUNIT_DISPLAY(("SUCCESS: Output unit is not blocked"));
            test_success();
        end
    endrule
endmodule 