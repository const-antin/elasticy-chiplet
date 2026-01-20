import Vector::*;
import Types::*;
import GetPut::*;
import StmtFSM::*;
import FIFOF::*;
import FShow::*;
import Parameters::*;
import CommitIfc::*;
import DReg::*;
import StmtFSM::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_OUTPUTUNIT
    `define DEBUG_OUTPUTUNIT_DISPLAY(args) $display args
`else
    `define DEBUG_OUTPUTUNIT_DISPLAY(args) if (False) $display args
`endif

interface OutputUnit_IFC;
    // Inputs: id of calling unit, and ID of its new target for the given port (if any)
    // Returns: if output was blocked in the last cycle. 
    method ActionValue#(Bool) reconfigure(StreamID new_unit_id, Maybe#(GlobalPortID) new_target_id, Bit#(1) was_full);

    interface RecvCommit#(Tuple2#(ChannelMessage, Bool)) recv;
    interface SendCommit#(Tuple2#(ChannelMessage, Bool)) send;

    method Bool blocked();
endinterface 

(* synthesize *)
module mkOutputUnit (OutputUnit_IFC);
    Reg#(StreamID) unit_id <- mkRegU;
    Reg#(Maybe#(GlobalPortID)) target_id <- mkReg(tagged Invalid);
    
    PulseWire reconfiguring <- mkPulseWire;
    PulseWire sent_block <- mkPulseWire;

    Reg#(Maybe#(Tuple2#(StreamID, GlobalPortID))) block_token <- mkConfigReg(tagged Invalid);

    Wire#(Tuple2#(ChannelMessage, Bool)) recent_input <- mkWire;
    Wire#(Tuple2#(ChannelMessage, Bool)) staged_message <- mkWire;
    PulseWire staged_message_pulse <- mkPulseWire;
    Wire#(Bool) dequeue_staged <- mkDWire(False);


    Reg#(Bool) out_was_full <- mkDReg(False);

    rule has_block_token if (isValid(block_token));
        `DEBUG_OUTPUTUNIT_DISPLAY(("Has block token: ", fshow(block_token.Valid)));
    endrule

    rule process_block_token if (isValid(block_token) &&& !reconfiguring);
        let bt = block_token.Valid;
        let tk = tuple2(ChannelMessage {body: tagged Tag_Unblock tpl_1(bt), id: tpl_2(bt), ctr: 0}, True);
        staged_message <= tk;
        staged_message_pulse.send();

        `DEBUG_OUTPUTUNIT_DISPLAY(("Enqueued unblock token into output unit"));
        `DEBUG_OUTPUTUNIT_DISPLAY(("Unblock token: ", fshow(tk)));
        sent_block.send();
    endrule

    rule passthrough_recent_input if (!isValid(block_token) &&& !reconfiguring &&& !sent_block);
        staged_message <= recent_input;
        staged_message_pulse.send();
    endrule

    rule dequeue_staged_block if (dequeue_staged && isValid(block_token) &&& !reconfiguring &&& sent_block);
        `DEBUG_OUTPUTUNIT_DISPLAY(("Dequeuing block token from output unit"));
        block_token <= tagged Invalid;
    endrule 

    rule get_out_was_full if (staged_message_pulse && !dequeue_staged);
        out_was_full <= True;
        `DEBUG_OUTPUTUNIT_DISPLAY(("Out was full! Tried to enqueue message: ", fshow(staged_message)));
    endrule

    interface RecvCommit recv;
        method Action datain(Tuple2#(ChannelMessage, Bool) msg);
            if (!isValid(block_token) &&& !reconfiguring &&& !sent_block) begin
                `DEBUG_OUTPUTUNIT_DISPLAY(("Current data in: ", fshow(msg)));
                recent_input <= msg;
            end
        endmethod

        method Bool accept();
            return !isValid(block_token) &&& !reconfiguring &&& !sent_block &&& dequeue_staged;
        endmethod
    endinterface 

    interface SendCommit send;
        method Action ack();
            dequeue_staged <= True;
        endmethod

        method Tuple2#(ChannelMessage, Bool) dataout();
            return staged_message;
        endmethod
    endinterface

    method ActionValue#(Bool) reconfigure(StreamID new_unit_id, Maybe#(GlobalPortID) new_target_id, Bit#(1) was_full) if (!isValid(block_token));
        // Use the OLD target_id (before updating) for the block token
        reconfiguring.send();
        if ((was_full != 0) &&& target_id matches tagged Valid .tid) begin
            `DEBUG_OUTPUTUNIT_DISPLAY(("Enqueuing block token to old target: ", fshow(tid)));
            block_token <= tagged Valid tuple2(unit_id, tid);
        end else begin
            `DEBUG_OUTPUTUNIT_DISPLAY(("Not enqueuing block token"));
            block_token <= tagged Invalid;
        end

        unit_id <= new_unit_id;
        target_id <= new_target_id;

        return out_was_full;
    endmethod

    method Bool blocked();
        return out_was_full || isValid(block_token);
    endmethod
endmodule 

module mkOutputUnitTest (Empty);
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

module mkOutputUnitStaysIdleTest (Empty);
    OutputUnit_IFC unit <- mkOutputUnit;

    Reg#(UInt#(32)) ctr <- mkReg(0);

    rule count;
        ctr <= ctr + 1;
    endrule

    rule get_if_blocked;
        if (unit.blocked()) begin
            `DEBUG_OUTPUTUNIT_DISPLAY(("ERROR: Output unit is blocked"));
            $fatal(1);
        end else begin
            `DEBUG_OUTPUTUNIT_DISPLAY(("SUCCESS: Output unit is not blocked"));
            $finish(0);
        end
    endrule
endmodule 