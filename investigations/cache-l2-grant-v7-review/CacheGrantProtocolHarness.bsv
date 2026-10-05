package CacheGrantProtocolHarness;
import RWire::*;
import DamNodeProtocol::*;
(* synthesize *)
module mkCacheGrantProtocolHarness(Empty);
    RWire#(Bit#(2112)) frame <- mkRWire;
    Reg#(Bit#(64)) cycle <- mkReg(0);
    rule begin_cycle;
        let command <- damL2Begin(24,16);
        frame.wset(command);
    endrule
    rule end_cycle(isValid(frame.wget));
        let command=fromMaybe(0,frame.wget);
        if(command[7:0]==4) begin let xy <- node_location; end
        Bit#(32) r=command[7:0]==0 ? zeroExtend(damOffchipReadGrants(command)) : 0;
        Bit#(32) w=command[7:0]==0 ? zeroExtend(damOffchipWriteGrants(command)) : 0;
        node_end_v7(cycle, command[7:0]==4 ? 32 : 1, 0, 0, r, w);
        cycle<=cycle+1;
    endrule
endmodule
endpackage
