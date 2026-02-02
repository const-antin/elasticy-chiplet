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
import Types::*;
import Configs::*;
import TestBase::*;

module mkPMUGridSmoke(Test);
    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    let input_fifos <- replicateM(mkFIFOF);
    let output_fifos <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 });

    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 4, 1, 0);

    rule disp_output_fifos;
        $display("output_fifos: ", fshow(output_fifos[1].first));
        output_fifos[1].deq;
    endrule 

    rule loop_token;
        input_fifos[1].enq(output_fifos[0].first);
        output_fifos[0].deq;
        $display("loop_token: ", fshow(output_fifos[0].first));
    endrule 

    let fsm <- mkAutoFSM(
        seq
            action
                let x <- pmu_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
                    rank: 0,
                    data_input_idx: 0,
                    token_input_idx: 0,
                    token_output_idx: 1,
                    data_output_idx: 1,
                    prevLocation: tagged Invalid
                });
            endaction
            action 
                input_fifos[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 });
            endaction
            action 
                input_fifos[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 1, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 });
            endaction
            repeat(512) noAction;
            test_success();
        endseq);
endmodule 