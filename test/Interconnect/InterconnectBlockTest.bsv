import Interconnect::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import GetPut::*;
import InterconnectTypes::*;
import TestBase::*;

module mkInterconnectBlockTest(Test);
    InterconnectIfc#(4, 1) interconnect <- mkInterconnect(2, 0);

    let sender_2 <- mkAutoFSM(
        seq
        repeat(10) action 
            interconnect.put[0][1].put(DataWithTarget { data: unpack(0), x: 2, y: 0 });
        endaction
    endseq);

    let sender_1 <- mkAutoFSM(seq
        while (True) action 
            interconnect.put[0][0].put(DataWithTarget { data: unpack(0), x: 3, y: 0 });
        endaction
    endseq);

    let receiver <- mkAutoFSM(seq
        while (True) action 
            let x <- interconnect.get[0][3].get();
            $display("Received data: ", fshow(x));
        endaction
    endseq);

endmodule