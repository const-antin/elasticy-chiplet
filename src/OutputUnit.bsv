import Vector::*;
import Types::*;
import GetPut::*;
import StmtFSM::*;
import FIFO::*;
import FShow::*;

interface OutputUnit_IFC;
    method ActionValue#(MessageCtr) configure(StreamID old_id, MessageCtr new_ctr, GlobalPortID new_id);
    interface Put#(ChannelMessage) put; 
endinterface 

module mkOutputUnit#(
    Put#(ChannelMessage) out
) (OutputUnit_IFC);
    Reg#(MessageCtr) ctr <- mkReg(0);
    Reg#(StreamID) o_id <- mkRegU;
    Reg#(GlobalPortID) n_id <- mkRegU;

    interface Put put;
        method Action put(ChannelMessage msg);
            if (msg.id.sid != o_id) begin 
                $display("ERROR: Old id does not match expected value");
                $finish(-1);
            end 

            msg.ctr = ctr;
            ctr <= ctr + 1;
            msg.id = n_id;
            out.put(msg);
        endmethod 
    endinterface

    method ActionValue#(MessageCtr) configure(StreamID old_id, MessageCtr new_ctr, GlobalPortID new_id);
        ctr <= new_ctr;
        o_id <= old_id;
        n_id <= new_id;
        return ctr;
    endmethod
endmodule 