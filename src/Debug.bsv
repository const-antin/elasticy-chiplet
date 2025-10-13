package Debug;

import Types::*;
import Operation::*;

interface DebugOperation;
    method Action put(Int#(32) input_port, ChannelMessage msg);
    method ActionValue#(ChannelMessage) get(Int#(32) output_port);
endinterface

module mkDebugOperation#(Operation_IFC op, String name) (DebugOperation);
    method Action put(Int#(32) input_port, ChannelMessage msg);
        case (msg) matches
            tagged Tag_EndToken .end_val: begin
                $display("DebugOperation: %s put <%d, EndToken>", name, input_port);
            end
            tagged Tag_Data .data_tuple: begin
                let st = tpl_2(data_tuple);
                $display("DebugOperation: %s put <%d, %d>", name, input_port, st);
            end
            default: begin
                $display("DebugOperation: %s put <%d, UNKNOWN>", name, input_port);
            end
        endcase
        op.put(input_port, msg);
    endmethod

    method ActionValue#(ChannelMessage) get(Int#(32) output_port);
        let msg <- op.get(output_port);
        case (msg) matches
            tagged Tag_EndToken .end_val: begin
                $display("DebugOperation: %s get <%d, EndToken>", name, output_port);
            end
            tagged Tag_Data .data_tuple: begin
                let st = tpl_2(data_tuple);
                $display("DebugOperation: %s get <%d, %d>", name, output_port, st);
            end
            default: begin
                $display("DebugOperation: %s get <%d, UNKNOWN>", name, output_port);
            end
        endcase
        return msg;
    endmethod
endmodule

endpackage