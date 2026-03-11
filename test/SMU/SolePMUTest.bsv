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

    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;

    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));

    Reg#(ChannelMessage) data_message <- mkRegU;

    mkAutoFSM(
        seq
            action 
                my_id <= tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
                
                Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize BufferizeConfig {
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096
                };
                let x <- pmu_unit.set_new_config(cfg);
            endaction 
            action
                let msg1 = ChannelMessage { 
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, 
                    ctr: 0 
                };
                input_fifos[0].enq(pack(msg1));
            endaction
            action
                let msg2 = ChannelMessage { 
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 1, 0, 0), 
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, 
                    ctr: 0 
                };
                input_fifos[0].enq(pack(msg2));
            endaction
            while (!output_fifos[1].notEmpty) noAction;
                
            action 
                ChannelMessage msg = unpack(output_fifos[1].first);
                output_fifos[1].deq;

                data_message <= msg;
                $display("output (token): ", fshow(msg.body));
            endaction 
            action 
                $display("data_message: ", fshow(data_message));
                ChannelMessage token_msg = data_message;
                if (data_message.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_tok} = inner_tuple;
                    token_msg.body = tagged Tag_Inner tuple4(inner_data, st, 0, end_tok);
                end
                input_fifos[1].enq(pack(token_msg));
            endaction 
            repeat (5)
                action 
                    ChannelMessage msg = unpack(output_fifos[0].first);
                    output_fifos[0].deq;
                    $display("output (data): ", fshow(msg.body));
                endaction 
            repeat(50) noAction();
            test_success();
        endseq
    );

endmodule
