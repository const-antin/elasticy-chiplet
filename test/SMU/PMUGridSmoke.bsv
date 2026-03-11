import CPMUGrid::*;
import PMU::*;
import Parameters::*;
import Types::*;
import Vector::*;
import ReconfigurableMemoryUnit::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import FIFO::*;
import FIFOF::*;
import Configs::*;
import TestBase::*;

module mkPMUGridSmoke(Test);
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 });

    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;

    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 3, 1, 0, neighbor_in, neighbor_out, replicate(False));

    rule disp_output_fifos;
        ChannelMessage msg = unpack(output_fifos[1].first);
        $display("output_fifos: ", fshow(msg));
        output_fifos[1].deq;
    endrule 

    rule loop_token;
        ChannelMessage tk = unpack(output_fifos[0].first);
        let {data, st, stage, endt} = tk.body.Tag_Inner;
        let x = tuple4(data, st, 0, endt);

        input_fifos[1].enq(pack(ChannelMessage { body: tagged Tag_Inner x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 }));
        output_fifos[0].deq;
        $display("loop_token: ", fshow(tk));
    endrule 

    let fsm <- mkAutoFSM(
        seq
            action
                let x <- pmu_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 0,
                    data_output_idx: 1,
                    storage_limit: 2
                });
            endaction
            action
                pmu_unit.set_default_config();
            endaction
            action 
                input_fifos[0].enq(pack(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 }));
            endaction
            action 
                input_fifos[0].enq(pack(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 1, 1, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 }));
            endaction
            repeat(512) noAction;
            test_success();
        endseq);
endmodule 
