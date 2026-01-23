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

module mkReconfigurableMemoryUnitTest(Empty);

    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    let input_fifos <- replicateM(mkFIFOF);
    let output_fifos <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let memory_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0);
    

    let fsm <- mkAutoFSM(
        seq
            action
                my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0};
                $display("my_id: ", fshow(my_id));
            endaction
            action
                input_fifos[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0}, ctr: 0 });
                $display("input_fifos[0]: ");
            endaction 
            action 
                $display("output_fifos[0]: ", fshow(output_fifos[0].first));
                output_fifos[0].deq;
            endaction 
        endseq
    );

endmodule