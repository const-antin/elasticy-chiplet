package NodeProtocolV4Harness;
import Vector::*;
import RWire::*;
import Parameters::*;
import InterconnectTypes::*;
import HybridVCTypes::*;
import ModernHeteroSystemImports::*;
import DamNodeProtocol::*;

(* synthesize *)
module mkNodeProtocolV4Harness(Empty);
    RWire#(Bit#(2112)) frame <- mkRWire;
    Reg#(Bit#(64)) cycle <- mkReg(0);
    Vector#(DamLaneCount,PulseWire) transfer <- replicateM(mkPulseWire);
    PulseWire located <- mkPulseWire;
    rule begin_cycle;
        let command <- damBegin;
        frame.wset(command);
    endrule
    Bit#(2112) command = fromMaybe(0,frame.wget);
    rule location_frame(isValid(frame.wget) && command[31:0] == 4);
        let xy <- node_location;
        located.send;
    endrule
    for (Integer i=0; i<valueOf(DamLaneCount); i=i+1) begin
        rule echo(isValid(frame.wget) && command[64+i] == 1 && command[1088+i] == 1);
            let value <- node_input(fromInteger(i));
            node_output(fromInteger(i),value);
            transfer[i].send;
        endrule
    end
    rule end_cycle(isValid(frame.wget));
        Bit#(1024) mask = 0;
        for (Integer i=0; i<valueOf(DamLaneCount); i=i+1) mask[i] = pack(transfer[i]);
        node_end(cycle,located ? 32 : 1,mask,mask);
        cycle <= cycle+1;
    endrule
endmodule
endpackage
