import ReconfigurableScalarUnit::*;
import Parameters::*;
import Types::*;
import FIFOF::*;
import Vector::*;
import StmtFSM::*;
import Configs::*;
import SpecialFIFOs::*;
import TestBase::*;

module mkScalarUnaryMapTest (Test);

    // Create ALU for binary operations
    ALU alu <- mkALU();

    // Create input/output FIFOs for BinaryMap (4 inputs, 4 outputs)
    Vector#(BINARYMAP_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF());
    Vector#(BINARYMAP_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkPipelineFIFOF());

    // Create registers needed by BinaryMap
    Reg#(SelectedCU) selected_cu <- mkReg(BinaryMap_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID{
        sid: StreamID { id: 0, compute_type: ComputeType_CU },
        pid: 0
    });

    // Instantiate BinaryMap directly
    let binary_map <- mkBinaryMap(
        alu.compute_binary,
        input_fifos,
        output_fifos,
        selected_cu,
        my_id,
        0  // stage_position
    );

    mkAutoFSM (
        seq
        par 
        seq 
            action 
                // Configure BinaryMap: use input ports 0 and 1, output on port 0
                Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx_vec = replicate(0);
                input_idx_vec[0] = 0;
                input_idx_vec[1] = 1;
                BinaryMapConfig cfg = BinaryMapConfig {
                    opc: ADD_BF16,
                    input_idx: input_idx_vec,
                    output_idx: 0
                };
                let _ <- binary_map.set_new_config_raw(tagged Valid cfg);
                $display("Configured BinaryMap");
            endaction 
            
            action
                // Send two input tiles on different ports
                ChannelMessage input_msg1 = ChannelMessage {
                    body: tagged Tag_Inner tuple3(
                        tagged Tag_Tile 0,  // First tile
                        0,  // inner_count
                        0   // stage position (must match the unit's stage_position)
                    ),
                    id: my_id.Valid,
                    ctr: 0
                };
                ChannelMessage input_msg2 = ChannelMessage {
                    body: tagged Tag_Inner tuple3(
                        tagged Tag_Tile 1,  // Second tile
                        0,  // inner_count
                        0   // stage position
                    ),
                    id: my_id.Valid,
                    ctr: 0
                };
                input_fifos[0].enq(input_msg1);
                input_fifos[1].enq(input_msg2);
                $display("Sent input tiles");
            endaction 

            action 
                ChannelMessage msg_wrong_stage_id = ChannelMessage {
                    body: tagged Tag_Inner tuple3(
                        tagged Tag_Tile 2,  // First tile
                        0,  // inner_count
                        5   // stage position
                    ),
                    id: my_id.Valid,
                    ctr: 0
                };
                input_fifos[0].enq(msg_wrong_stage_id);
                $display("Sent input (wrong stage id)");
            endaction 
// 
            action 
                ChannelMessage msg_wrong_cid = ChannelMessage {
                    body: tagged Tag_Inner tuple3(
                        tagged Tag_Tile 0,  // First tile
                        0,  // inner_count
                        0   // stage position
                    ),
                    id: GlobalPortID{sid: StreamID { id: 42, compute_type: ComputeType_CU }, pid:1},
                    ctr: 5
                };
                input_fifos[1].enq(msg_wrong_cid);
                $display("Sent input (wrong cid)");
            endaction
        endseq 
        seq 
            while (!output_fifos[0].notEmpty) noAction;
            action 
                // Wait for and read the result
                let result = output_fifos[0].first;
                output_fifos[0].deq;
                $display("Got result: ", fshow(result));
            endaction 

            par 
            action 
                let result = output_fifos[0].first;
                output_fifos[0].deq;
                $display("Should passed through (wrong stage id): ", fshow(result));
            endaction

            action 
                let result = output_fifos[1].first;
                output_fifos[1].deq;
                $display("Should passed through (wrong cid): ", fshow(result));
            endaction 
            endpar 
        endseq 
        endpar
        action
            test_success();
        endaction
        endseq
    );
endmodule
