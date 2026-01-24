import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_Any::*;
import CPMUGrid::*;
import PMU::*;
import TestBase::*;

module mkPMUTest(Test);

    // Instantiate the C grid to ensure the tick rule runs
    // This is necessary for the C-side PMU processing to work
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    // Create the reconfigurable PMU unit
    let pmu_unit <- mkReconfigurablePMU_3META_COMPUTE(0, 0);

    // Create adapters for input/output communication
    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) input_adapters <- replicateM(mkFIFOFToSendCommit);
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(Tuple2#(ChannelMessage, Bool))) output_adapters <- replicateM(mkRecvCommitToFIFOF);

    // Connect the adapters to the PMU unit
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(input_adapters[i].send, pmu_unit.recvs[i]);
        mkConnection(pmu_unit.sends[i], output_adapters[i].recv);
    end

    Reg#(ChannelMessage) data_message <- mkRegU;

    mkAutoFSM(
        seq
            action 
                // Create configuration with BufferizeConfig for PMU stage
                let cfg = ReconfigurablePMU_3META_COMPUTE_Config {
                    pmu1: tagged Valid tagged Tag_Bufferize BufferizeConfig {
                        rank: 1,
                        data_input_idx: 0,
                        token_input_idx: 1,
                        token_output_idx: 1,
                        data_output_idx: 0
                    },
                    mu1: tagged Invalid,
                    mu2: tagged Invalid,
                    mu3: tagged Invalid,
                    cu1: tagged Invalid,
                    id: StreamID { id: 0, compute_type: ComputeType_PMU },
                    ready: False,
                    targets: replicate(tagged Invalid)
                };
                // Set targets for output ports
                cfg.targets[0] = tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
                cfg.targets[1] = tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 1 };
                let x <- pmu_unit.reconfigure_me(cfg);
            endaction 
            // Send input messages
            input_adapters[0].fifof.enq(ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 });
            input_adapters[0].fifof.enq(ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 1), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 });
            action 
                // Receive from output port 1 (token output)
                let {msg, to_preempt} = output_adapters[1].fifof.first;
                output_adapters[1].fifof.deq;
                let x = msg.body;
                if (x matches tagged Tag_Data .d) begin
                    x = tagged Tag_Data tuple2(tpl_1(d), tpl_2(d));
                end
                data_message <= ChannelMessage { body: x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 1 }, ctr: 0 };
                $display("output: ", fshow(msg.body));
            endaction 
            action 
                $display("data_message: ", fshow(data_message));
                // Send token back to input port 1
                input_adapters[1].fifof.enq(data_message);
            endaction 
            repeat (5)
                action 
                    // Receive data from output port 0
                    let {msg, to_preempt} = output_adapters[0].fifof.first;
                    output_adapters[0].fifof.deq;
                    $display("output (data): ", fshow(msg.body));
                endaction 
            repeat(50) noAction();
            test_success();
        endseq
    );

endmodule