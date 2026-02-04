import CommitToFIFO::*;
import FIFOF::*;
import ReconfigurableMetaGroup::*;
import Parameters::*;
import Types::*;
import Vector::*;
import Connectable::*;

module mkMetaGroupTest(Empty);
    ReconfigurableMetaGroup meta_group <- mkReconfigurableMetaGroup;
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs <- replicateM(mkFIFOF);
   
    for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
        mkConnection(inputs[i], meta_group.recvs[i]);
        mkConnection(outputs[i], meta_group.sends[i]);
    end

endmodule