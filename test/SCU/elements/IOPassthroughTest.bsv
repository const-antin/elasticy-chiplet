import Types::*;
import Parameters::*;
import Reconfigurable_IO_3META::*;
import Reconfigurable_Any::*;
import CPMUGrid::*;
import PMU::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;
import StmtFSM::*;
import Vector::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import TestBase::*;

module mkIOPassthroughTest (Test);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) in <- replicateM(mkFIFOF);
    FIFOF#(DataWithTarget) o <- mkFIFOF;

    FIFOF#(RequestChannel) response_fifo <- mkFIFOF;

    let x <- mkReconfigurableIO_3META(Location { x: 0, y: 0 });
    for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
        mkConnection(in[i], x.recvs[i]);
    end
    mkConnection(x.sends[0], o);

    rule drain_response;
        if (x.public_output_handshakes[0].has_next_request_to_scheduler()) begin
            let response <- x.public_output_handshakes[0].get_next_request_to_scheduler();
            response_fifo.enq(response);
        end
    endrule 

    rule print_response;
        $display("Response: ", fshow(o.first));
        o.deq;
    endrule 

    mkAutoFSM(
        seq
            action 
                let _ <- x.reconfigure_me(ReconfigurableIO_3META_Config {
                    io1: tagged Invalid,
                    mu1: tagged Invalid,
                    mu2: tagged Invalid,
                    mu3: tagged Invalid,
                    id: StreamID { id: 0, compute_type: ComputeType_IO },
                    targets: replicate(tagged Valid GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_IO }, pid: 0 }),
                    ready: False
                }, 0);
            endaction 
            action 
                for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                    in[i].enq(ChannelMessage { body: tagged Tag_Divider, id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: truncate(i) }, ctr: 0 });
                end
            endaction 
            action 
                in[0].enq(ChannelMessage { body: tagged Tag_Request ChannelMessageRequestType { location: Location { x: 0, y: 0 }, ctr: 0 }, id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_IO }, pid: 0 }, ctr: 0 });
            endaction 
            action 
                in[0].enq(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 }, ctr: 0 });
            endaction 
            action 
                let request = response_fifo.first;
                response_fifo.deq;
                x.public_output_handshakes[0].put_response(tagged Tag_Response Response { request: request.Tag_Request, location: Location { x: 1, y: 0 } });
            endaction 
            repeat(512) noAction();
            test_success();
        endseq
    );
endmodule 
