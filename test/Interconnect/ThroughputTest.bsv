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
import SpecialFIFOs::*;
import Connectable::*;

module mkMyInterconnect(InterconnectIfc#(1, 6));
    let interconnect <- mkInterconnect(12, 0);
    return interconnect;
endmodule

module mkSimpleInterconnectTest(Test);
    InterconnectIfc#(1, 6) interconnect <- mkMyInterconnect;

    let input_fifo <- mkPipelineFIFOF;
    let output_fifo <- mkPipelineFIFOF;

    mkConnection(input_fifo, interconnect.recv[1][0]);
    mkConnection(interconnect.get[5][0], toPut(output_fifo));

    let msg_in = DataWithTarget { data: ChannelMessage { id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }, body: unpack(0), ctr: 0 }, x: 0, y: 5 };

    Reg#(UInt#(32)) rcv_count <- mkReg(0);
    Reg#(UInt#(32)) snd_count <- mkReg(0);
    UInt#(32) num_messages = 1024;

    rule send if (snd_count < num_messages);
        input_fifo.enq(msg_in);
        snd_count <= snd_count + 1;
    endrule 

    rule recv if (rcv_count < num_messages);
        let x = output_fifo.first;
        output_fifo.deq;
        if (x != msg_in.data) begin
            $display("Error: Received data does not match expected data: %s", fshow(x));
            $display("Expected data: %s", fshow(msg_in.data));
            test_failure();
        end
        rcv_count <= rcv_count + 1;
    endrule

    rule finish if (rcv_count == num_messages && snd_count == num_messages);
        $display("All messages received");
        let t <- get_time();
        $display("Throughput: %d messages in %d cycles", num_messages, t);

        if (truncate(t) > (num_messages + num_messages / 10)) begin
            $display("Interconnect throughput test failed: %d cycles >>> %d cycles", t, num_messages + num_messages / 10);
            test_failure();
        end
        $display("Interconnect throughput test passed");
        test_success();
    endrule
endmodule 