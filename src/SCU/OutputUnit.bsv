import Vector::*;
import Types::*;
import GetPut::*;
import StmtFSM::*;
import FIFOF::*;
import FShow::*;

interface OutputUnit_IFC;
    method ActionValue#(MessageCtr) configure(StreamID old_id, MessageCtr new_ctr, Maybe#(GlobalPortID) new_id);
    interface FIFOF#(ChannelMessage) put;
endinterface 

module mkOutputUnit#(
    FIFOF#(ChannelMessage) out
) (OutputUnit_IFC);
    Reg#(MessageCtr) ctr <- mkReg(0);
    Reg#(StreamID) o_id <- mkRegU;
    Reg#(Maybe#(GlobalPortID)) n_id <- mkRegU;

    interface FIFOF put;
        method Action enq(ChannelMessage msg);
            if (msg.id.sid != o_id) begin 
                $display("ERROR: Old id does not match expected value");
                $finish(-1);
            end 

            msg.ctr = ctr;
            ctr <= ctr + 1;
            // msg.id = n_id;
            case (n_id) matches
                tagged Valid .ng: msg.id = ng;
                tagged Invalid:      msg.id = msg.id;
            endcase
            out.enq(msg);
        endmethod 

        method Bool notFull();
            return out.notFull;
        endmethod

        method ChannelMessage first();
            let x = $display("Not implemented");
            let y = $finish(-1);
            return ?;
        endmethod
        
        method Action deq();
            let x = $display("Not implemented");
            let y = $finish(-1);
        endmethod
    endinterface

    method ActionValue#(MessageCtr) configure(StreamID old_id, MessageCtr new_ctr, Maybe#(GlobalPortID) new_id);
        ctr <= new_ctr;
        o_id <= old_id;
        n_id <= new_id;
        return ctr;
    endmethod
endmodule 