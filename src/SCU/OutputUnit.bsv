import Vector::*;
import Types::*;
import GetPut::*;
import StmtFSM::*;
import FIFOF::*;
import FShow::*;
import Parameters::*;

interface OutputUnit_IFC;
    method ActionValue#(Tuple2#(MessageCtr, Bool)) configure(StreamID new_unit_id, Maybe#(GlobalPortID) new_target_id);
    interface FIFOF#(Tuple2#(ChannelMessage, Bool)) put;
endinterface 

module mkOutputUnit#(
    FIFOF#(Tuple2#(ChannelMessage, Bool)) out
) (OutputUnit_IFC);
    Reg#(MessageCtr) ctr <- mkReg(0);
    Reg#(StreamID) unit_id <- mkRegU;
    Reg#(Maybe#(GlobalPortID)) target_id <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    PulseWire sent_block <- mkPulseWire;

    Reg#(Maybe#(Tuple2#(StreamID, GlobalPortID))) block_token <- mkReg(tagged Invalid);

    rule process_block_token if (isValid(block_token) &&& !reconfiguring &&& out.notFull);
        let bt = block_token.Valid;
        let tk = tuple2(ChannelMessage {body: tagged Tag_Unblock tpl_1(bt), id: tpl_2(bt), ctr: 0}, False);
        out.enq(tk);
        block_token <= tagged Invalid;
        $display("Enqueued unblock token into output unit");
        $display("Unblock token: ", fshow(tk));
        sent_block.send();
    endrule

    interface FIFOF put;
        method Action enq(Tuple2#(ChannelMessage, Bool) msg) if (!reconfiguring &&& !isValid(block_token) &&& !sent_block);
            out.enq(msg);
        endmethod 

        method Bool notFull();
            return out.notFull &&& !isValid(block_token) &&& !reconfiguring &&& !sent_block;
        endmethod

        method Tuple2#(ChannelMessage, Bool) first();
            let x = $display("OutputUnit: first not implemented");
            let y = $finish(-1);
            return ?;
        endmethod
        
        method Action deq();
            let x = $display("ChannelMessage: deq not implemented");
            let y = $finish(-1);
        endmethod
    endinterface

    method ActionValue#(Tuple2#(MessageCtr, Bool)) configure(StreamID new_unit_id, Maybe#(GlobalPortID) new_target_id) if (!isValid(block_token));
        // Use the OLD target_id (before updating) for the block token
        let old_target_id = target_id;
        
        unit_id <= new_unit_id;
        target_id <= new_target_id;

        reconfiguring.send();
        if (!out.notFull &&& old_target_id matches tagged Valid .tid) begin
            $display("Enqueuing block token to old target: ", fshow(tid));
            block_token <= tagged Valid tuple2(unit_id, tid);
        end else begin
            $display("Not enqueuing block token");
            block_token <= tagged Invalid;
        end
        return tuple2(ctr, out.notFull);
    endmethod
endmodule 