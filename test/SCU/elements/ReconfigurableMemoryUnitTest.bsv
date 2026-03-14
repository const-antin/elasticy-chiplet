import Vector::*;
import Reconfigurable_Any::*;
import ReconfigurableMemoryUnit::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import CPMUGrid::*;
import PMU::*;
import TestBase::*;

module mkReconfigurableMemoryUnitTest(Test);

    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;

    let memory_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));

    let fsm <- mkAutoFSM(
        seq
            action
                my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0};
                $display("my_id: ", fshow(my_id));
            endaction
            action
                input_fifos[0].enq(pack(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0}, ctr: 0 }));
                $display("input_fifos[0]: ");
            endaction 
            action 
                ChannelMessage out0 = unpack(output_fifos[0].first);
                $display("output_fifos[0]: ", fshow(out0));
                output_fifos[0].deq;
            endaction 
            action 
                let x <- memory_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096
                });
                $display("x: ", fshow(x));
            endaction 
            action 
                memory_unit.set_default_config();
            endaction 
            action 
                input_fifos[0].enq(pack(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 4, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0}, ctr: 0 }));
            endaction 
            action 
                ChannelMessage out1 = unpack(output_fifos[1].first);
                $display("Token output: output_fifos[1].first: ", fshow(out1));
            endaction 
            action 
                ChannelMessage tk_input = unpack(output_fifos[1].first);
                let {inner_data, st, inner_count, end_tok} = tk_input.body.Tag_Inner;
                tk_input.body = tagged Tag_Inner tuple4(inner_data, st, 0, end_tok);
                input_fifos[1].enq(pack(tk_input));
                output_fifos[1].deq;
                $display("Looped token back to input");
            endaction 
            action 
                ChannelMessage out0b = unpack(output_fifos[0].first);
                $display("output_fifos[0]: ", fshow(out0b));
                output_fifos[0].deq;
            endaction 
            action 
                input_fifos[2].enq(pack(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 4, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0}, ctr: 0 }));
            endaction 
            action 
                ChannelMessage out2 = unpack(output_fifos[2].first);
                $display("output_fifos[2]: ", fshow(out2));
                output_fifos[2].deq;
            endaction 
            action
                $display("SUCCESS: ReconfigurableMemoryUnitTest finished successfully");
                test_success();
            endaction
        endseq
    );

endmodule
