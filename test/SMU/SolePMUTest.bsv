import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import CPMUGrid::*;
import PMU::*;
import TestBase::*;

module mkPMUTest(Test);

    // Instantiate the C grid to ensure the tick rule runs
    // This is necessary for the C-side PMU processing to work
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    // Create input and output FIFOs for the MemoryUnit
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkPipelineFIFOF);

    // Create a register for the unit's ID
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    // Create the MemoryUnit (PMU) directly
    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, 0, 0, my_id, 0);

    Reg#(ChannelMessage) data_message <- mkRegU;

    mkAutoFSM(
        seq
            action 
                // Set the unit ID
                my_id <= tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
                
                // Create configuration with BufferizeConfig for PMU
                let cfg = tagged Valid tagged Tag_Bufferize BufferizeConfig {
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    prevLocation: tagged Invalid
                };
                let x <- pmu_unit.set_new_config(cfg);
            endaction 
            // Send input messages - wrap in Tag_Inner for stage 0
            action
                let msg1 = ChannelMessage { 
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile 0, 0, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, 
                    ctr: 0 
                };
                input_fifos[0].enq(msg1);
            endaction
            action
                let msg2 = ChannelMessage { 
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile 0, 1, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, 
                    ctr: 0 
                };
                input_fifos[0].enq(msg2);
            endaction
            while (!output_fifos[1].notEmpty) noAction;
                
            action 
                // Receive from output port 1 (token output)
                // Store the message - it should be Tag_Inner with stage 1
                let msg = output_fifos[1].first;
                output_fifos[1].deq;

                data_message <= msg;
                $display("output (token): ", fshow(msg.body));
            endaction 
            action 
                $display("data_message: ", fshow(data_message));
                // Send token back to input port 1 - reset stage to 0 for Tag_Inner messages
                ChannelMessage token_msg = data_message;
                if (data_message.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count} = inner_tuple;
                    token_msg.body = tagged Tag_Inner tuple3(inner_data, st, 0);
                end
                input_fifos[1].enq(token_msg);
            endaction 
            repeat (5)
                action 
                    // Receive data from output port 0
                    let msg = output_fifos[0].first;
                    output_fifos[0].deq;
                    $display("output (data): ", fshow(msg.body));
                endaction 
            repeat(50) noAction();
            test_success();
        endseq
    );

endmodule