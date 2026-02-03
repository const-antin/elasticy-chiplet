import Interconnect::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import GetPut::*;
import InterconnectTypes::*;
import CommitIfc::*;
import TestBase::*;
import FIFOF::*;
import FIFO::*;
import Connectable::*;

module mkMyInterconnect(InterconnectIfc#(3, 3));
    let interconnect <- mkInterconnect(2, 0);
    return interconnect;
endmodule

module mkSimpleInterconnectTest(Test);
    InterconnectIfc#(3, 3) interconnect <- mkMyInterconnect;

    let input_fifo <- mkFIFOF;
    let output_fifo <- mkFIFOF;

    mkConnection(input_fifo, interconnect.recv[0][0]);
    mkConnection(interconnect.get[1][1], output_fifo);

    let msg_in = DataWithTarget { data: ChannelMessage { id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }, body: unpack(0), ctr: 0 }, x: 1, y: 1 };

    let fsm <- mkAutoFSM(seq
        input_fifo.enq(msg_in);

        action 
            let x = output_fifo.first();
            output_fifo.deq();
            if (x != msg_in.data) begin
                $display("Error: Received data does not match expected data");
                test_failure();
            end
        endaction 
        test_success();
    endseq);
endmodule 