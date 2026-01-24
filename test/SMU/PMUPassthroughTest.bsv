import Types::*;
import Parameters::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_Any::*;
import CPMUGrid::*;
import PMU::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;
import StmtFSM::*;
import TestBase::*;

module mkPMUPassthroughTest (Test);
    Vector#(NUM_PMUS_X, Vector#(NUM_PMUS_Y, PMU_IFC)) cpmus <- mkCPMUGrid;

    let i <- replicateM(mkPipelineFIFOF);
    let o <- replicateM(mkPipelineFIFOF);

    let x <- mkReconfigurablePMU_3META_COMPUTE(Location { x: 0, y: 0 });
    for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
        mkConnection(i[i], x.recvs[i]);
    end
    mkConnection(x.sends[0], o0);

    rule do_response;
        $display("Answering request");
        if (x.public_output_handshakes[0].has_next_request_to_scheduler()) begin
            let request <- x.public_output_handshakes[0].get_next_request_to_scheduler();
            x.public_output_handshakes[0].put_response(ResponseChannel { request_id: request.request_id, response: tagged Valid (tagged Tag_Response Response { location: Location { x: 1, y: 0 } }) });
        end
    endrule 

    rule print_response;
        $display("Response: ", fshow(o.first));
        o.deq;
    endrule 

    mkAutoFSM(
        seq
            action 
                let _ <- x.reconfigure_me(ReconfigurablePMU_3META_COMPUTE_Config {
                    pmu1: tagged Invalid,
                    mu1: tagged Invalid,
                    mu2: tagged Invalid,
                    mu3: tagged Invalid,
                    cu1: tagged Invalid,
                    id: StreamID { id: 0, compute_type: ComputeType_PMU },
                    targets: replicate(tagged Valid GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 }),
                    ready: False
                }, 0);
            endaction 
            action 
                for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                    i[i].enq(ChannelMessage { body: tagged Tag_Divider, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: i }, ctr: 0 });
                end
            endaction 
            repeat(200) noAction();
            test_success();
        endseq
    );
endmodule 
