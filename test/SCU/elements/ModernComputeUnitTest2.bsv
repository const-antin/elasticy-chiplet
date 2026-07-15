import ReconfigurableScalarUnit::*;
import Parameters::*;
import Types::*;
import FIFOF::*;
import Vector::*;
import Connectable::*;
import StmtFSM::*;
import Configs::*;
import SpecialFIFOs::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import CommitToFIFO::*;
import Reconfigurable_Any::*;
import GetPut::*;
import TestBase::*;

module mkModernComputeUnitTest (Test);

    // Adapters for compute direct module
    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) inputs <- replicateM(mkFIFOFToSendCommit);
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(Tuple2#(ChannelMessage, Bool))) outputs <- replicateM(mkRecvCommitToFIFOF);

    let compute_direct <- mkReconfigurableCOMPUTE_DIRECT;
    
    // Connect internal_fifos to compute direct (input side)
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(inputs[i].send, compute_direct.recvs[i]);
        mkConnection(compute_direct.sends[i], outputs[i].recv);
    end

    mkAutoFSM (
        seq 
            par
            seq 
            action 
                let cd_config = ReconfigurableCOMPUTE_DIRECT_Config {
                    cu1: tagged Valid tagged Tag_UnaryMap UnaryMapConfig {opc: NEGATE_BF16, input_idx: 0, output_idx: 0, constant: 0 },
                    cu2: tagged Valid tagged Tag_UnaryMap UnaryMapConfig {opc: NEGATE_BF16, input_idx: 0, output_idx: 0, constant: 0 },
                    id: StreamID { id: 0, compute_type: ComputeType_CU },
                    ready: False,
                    targets: replicate(tagged Valid  GlobalPortID{sid: StreamID { id: 1, compute_type: ComputeType_CU }, pid:0})
                };
                let y <- compute_direct.reconfigure_me(cd_config);
                $display("y: ", fshow(y));
            endaction 
            inputs[0].fifof.enq(ChannelMessage{body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid:0}});
            inputs[0].fifof.enq(ChannelMessage{body: tagged Tag_Data tuple4(tagged Tag_Tile 1, 0, 0, 0), id: GlobalPortID{sid: StreamID { id: 2, compute_type: ComputeType_CU }, pid:0}});
            inputs[0].fifof.enq(ChannelMessage{body: tagged Tag_Inner tuple4(tagged Tag_Tile 2, 0, 1, 0), id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid:0}});
            inputs[0].fifof.enq(ChannelMessage{body: tagged Tag_Data tuple4(tagged Tag_Tile 3, 0, 0, 0), id: GlobalPortID{sid: StreamID { id: 1, compute_type: ComputeType_CU }, pid:1}});
            $display("put all inputs");
            endseq 
            seq 
            // input_fifos[1].enq(ChannelMessage{body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0), id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid:1}});
            await(outputs[0].fifof.notEmpty);
            action 
                let {msg, _} = outputs[0].fifof.first;
                outputs[0].fifof.deq;
                $display("t: ", fshow(msg));
            endaction 
            endseq 
            endpar 
            test_success();
        endseq 
    );
endmodule