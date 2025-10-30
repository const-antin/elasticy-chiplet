import Vector::*;
import Types::*;
import GetPut::*;
import StmtFSM::*;
import FIFOF::*;
import FShow::*;

interface OutputUnit_IFC;
    method ActionValue#(Tuple2#(MessageCtr, Bool)) configure(StreamID old_id, MessageCtr new_ctr, Maybe#(GlobalPortID) new_id);
    interface FIFOF#(ChannelMessage) put;
endinterface 

module mkOutputUnit#(
    FIFOF#(ChannelMessage) out
) (OutputUnit_IFC);
    Reg#(MessageCtr) ctr <- mkReg(0);
    Reg#(StreamID) unit_id <- mkRegU;
    Reg#(Maybe#(GlobalPortID)) target_id <- mkRegU;
    PulseWire reconfiguring <- mkPulseWire;
    PulseWire sent_block <- mkPulseWire;

    Reg#(Maybe#(Tuple3#(MessageCtr, StreamID, GlobalPortID))) block_token <- mkReg(tagged Invalid);

    rule process_block_token if (block_token matches tagged Valid .bt &&& !reconfiguring);
        if (out.notFull) begin
            let tk = ChannelMessage {body: tagged Tag_Unblock tpl_2(bt), id: tpl_3(bt), ctr: tpl_1(bt)};
            out.enq(tk);
            block_token <= tagged Invalid;
            $display("Enqueued unblock token into output unit");
            $display("Unblock token: ", fshow(tk));
            sent_block.send();
        end
    endrule

    interface FIFOF put;
        method Action enq(ChannelMessage msg) if (!reconfiguring &&& block_token matches tagged Invalid &&& !sent_block);
            ChannelMessage msg_out = msg;
            msg_out.ctr = ctr;
            case (target_id) matches
                tagged Valid .ng: msg_out.id = ng;
                tagged Invalid:      msg_out.id = msg.id;
            endcase
            ctr <= ctr + 1;
            $display("Enqueued message into output unit");
            $display("Message: ", fshow(msg_out));
            out.enq(msg_out);
        endmethod 

        method Bool notFull();
            return out.notFull &&& !isValid(block_token) &&& !reconfiguring &&& !sent_block;
        endmethod

        method ChannelMessage first();
            let x = $display("ChannelMessage: first not implemented");
            let y = $finish(-1);
            return ?;
        endmethod
        
        method Action deq();
            let x = $display("ChannelMessage: deq not implemented");
            let y = $finish(-1);
        endmethod
    endinterface

    method ActionValue#(Tuple2#(MessageCtr, Bool)) configure(StreamID new_unit_id, MessageCtr new_ctr, Maybe#(GlobalPortID) new_target_id) if (!isValid(block_token));
        ctr <= new_ctr;
        unit_id <= new_unit_id;
        target_id <= new_target_id;

        reconfiguring.send();
        if (!out.notFull &&& target_id matches tagged Valid .tid) begin
            $display("Enqueuing block token");
            block_token <= tagged Valid tuple3(ctr, unit_id, tid);
        end else begin
            $display("Not enqueuing block token");
            block_token <= tagged Invalid;
        end
        return tuple2(out.notFull ? ctr+1 : ctr, out.notFull);
    endmethod
endmodule 