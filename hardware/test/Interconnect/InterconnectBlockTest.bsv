import Interconnect::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import GetPut::*;
import InterconnectTypes::*;
import TestBase::*;
import CommitIfc::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Connectable::*;
import CommitIfc::*;

module mkInterconnectBlockTest(Test);
    InterconnectIfc#(4, 1) interconnect <- mkInterconnect(2, 0);

    FIFOF#(DataWithTarget) sender_0 <- mkPipelineFIFOF;
    FIFOF#(DataWithTarget) sender_1 <- mkPipelineFIFOF;
    FIFOF#(ChannelMessage) receiver_0 <- mkPipelineFIFOF;

    mkConnection(sender_0, interconnect.recv[0][0]);
    mkConnection(sender_1, interconnect.recv[0][1]);
    mkConnection(interconnect.get[0][3], receiver_0);

    let sender_2_fsm <- mkAutoFSM(
        seq
        repeat(10) action 
            sender_1.enq(DataWithTarget { data: unpack(0), x: 2, y: 0 });
        endaction
    endseq);

    let sender_1_fsm <- mkAutoFSM(seq
        repeat(50) action 
            sender_0.enq(DataWithTarget { data: unpack(0), x: 3, y: 0 });
        endaction
    endseq);

    let receiver_fsm <- mkAutoFSM(seq
        repeat(50) action 
            let x = receiver_0.first();
            receiver_0.deq();
            $display("Received data: ", fshow(x));
        endaction
    endseq);

endmodule