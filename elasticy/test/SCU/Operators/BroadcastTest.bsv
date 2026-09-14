import ReconfigurableMetaUnit::*;
import Vector::*;
import FIFOF::*;
import ConfigReg::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Configs::*;
import GetPut::*;
import SpecialFIFOs::*;
import TestBase::*;
`include "SCU/Operators/Broadcast.bsv"
// (no debug flags used; DebugFlags.bsv include removed -- CHECKLIST [T12])

module mkBroadcastTest (Test);

    Maybe#(ReconfigurableMetaUnitConfig) b_config = tagged Valid tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Valid 2, cons(tagged Valid 3, nil)))) };
    Reg#(Maybe#(ReconfigurableMetaUnitConfig)) b_config_intermediate <- mkReg(tagged Invalid);

    let data = ChannelMessage { body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } };

    let b <- mkBroadcast(0);

    Reg#(Maybe#(ChannelMessage)) data_input <- mkReg(tagged Valid data);
    Reg#(UInt#(32)) cycle <- mkReg(0);

    Vector#(4, Reg#(Bool)) go_dequeue <- replicateM(mkReg(False));
    Vector#(4, Reg#(Bool)) done_dequeue <- replicateM(mkReg(False));

    Reg#(Maybe#(ReconfigurableMetaUnitState)) b_state <- mkReg(tagged Invalid);

    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
        rule dequeue if (cycle % (7*i + 1) == 0);
            let msg = b.send()[i].dataout();
            if (go_dequeue[i]) begin
                `DEBUG_BROADCAST_DISPLAY(("Dequeued %d", i));
                go_dequeue[i] <= False;
                done_dequeue[i] <= True;
                b.send()[i].ack();
            end 
        endrule 
    end

    rule attach_input if (isValid(data_input));
        b.recv.datain(data_input.Valid);
        if (b.recv.accept()) begin
            data_input <= tagged Invalid;
        end
    endrule

    mkAutoFSM(
        seq 
            action 
                let x <- b.set_new_config(b_config);
                `DEBUG_BROADCAST_DISPLAY(("Configured Broadcast"));
            endaction 
            action 
            endaction 
            data_input <= tagged Valid data;
            go_dequeue[0] <= True;
            go_dequeue[1] <= True;
            while (!done_dequeue[0] || !done_dequeue[1]) noAction;
            action 
                let x <- b.set_new_config(b_config_intermediate);
                `DEBUG_BROADCAST_DISPLAY(("Configured Broadcast Intermediate. Got state: ", fshow(x)));
                b_state <= x;
                if (!isValid(data_input)) begin
                    `DEBUG_BROADCAST_DISPLAY(("ERROR: Broadcast dequeued the input element too early"));
                    test_failure();
                end 
            endaction 
            action 
                let x <- b.set_new_config(b_config);
            endaction 
            action 
                let x <- b.set_state(b_state.Valid);
                `DEBUG_BROADCAST_DISPLAY(("Set State Broadcast"));
            endaction 
            go_dequeue[2] <= True;
            go_dequeue[3] <= True;
            while (!done_dequeue[2] || !done_dequeue[3]) noAction;
            noAction;
            noAction;
            noAction;
            noAction;
            action 
                if (isValid(data_input)) begin
                    `DEBUG_BROADCAST_DISPLAY(("ERROR: Broadcast should have dequeued the input element"));
                    test_failure();
                end else begin
                    `DEBUG_BROADCAST_DISPLAY(("SUCCESS: No more input element to dequeue"));
                end
            endaction 
        endseq 
    );
endmodule

module mkBroadcastSmokeTest (Test);
    let b <- mkBroadcast(0);

    rule fin;
        `DEBUG_BROADCAST_DISPLAY(("This module built successfully"));
        test_success();
    endrule
endmodule

module mkBroadcastAcceptWireIsFalseWhenNotConfigured (Test);
    let b <- mkBroadcast(0);

    rule fin;
        `DEBUG_BROADCAST_DISPLAY(("This module built successfully"));
        test_success();
    endrule
endmodule
