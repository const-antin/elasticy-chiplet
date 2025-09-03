package Debug;

import Types::*;
import Operation::*;
import Parameters::*;
import FIFO::*;

module mkModuleInspector#(
    parameter String name,
    List#(FIFO#(ChannelMessage)) world_to_module,
    List#(FIFO#(ChannelMessage)) module_to_world,
    List#(FIFO#(ChannelMessage)) this_to_module,
    List#(FIFO#(ChannelMessage)) module_to_this
) (Empty);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cc;
        cc <= cc + 1;
    endrule

    for (Integer i = 0; i < List::length(world_to_module); i = i + 1) begin 
        rule pass_to_module;
            this_to_module[i].enq(world_to_module[i].first);
            $display("[cc:%d] %s, passing at %d", cc, name, i, fshow(world_to_module[i].first));
            world_to_module[i].deq;
        endrule
    end

    for (Integer i = 0; i < List::length(module_to_world); i = i + 1) begin 
        rule pass_to_world;
            module_to_world[i].enq(module_to_this[i].first);
            $display("[cc:%d] %s, output at %d ", cc, name, i, fshow(module_to_this[i].first));
            module_to_this[i].deq;
        endrule
    end

endmodule

endpackage