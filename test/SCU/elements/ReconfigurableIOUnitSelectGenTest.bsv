import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import PreemptionTable::*;
import Operation::*;
import ConfigReg::*;
import IOHelper::*;
import SelectGenHelper::*;
import MetaDataGenHelper::*;
import Configs::*;
import Transpose_tile::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import StmtFSM::*;
import TestBase::*;
import FShow::*;
import GetPut::*;

`include "src/SCU/elements/ReconfigurableIOUnit.bsv"

module mkReconfigurableIOUnitSelectGenTest(Test);
    let inputs <- replicateM(mkPipelineFIFOF());
    let outputs <- replicateM(mkPipelineFIFOF());
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    Bit#(4) id = 0;

    let x <- mkReconfigurableIOUnit(inputs, outputs, my_id, id);

    Vector#(8, UInt#(32)) tshape = replicate(0);
    tshape[0] = 64;
    tshape[1] = 1;
    tshape[2] = 1;
    ReconfigurableIOUnitConfig cfg = tagged Tag_SelectGen SelectGenCfg{
        output_idx: fromInteger(0), 
        tensor_shape: tshape, 
        file_path_id: fromInteger(0),
        id: GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0 }
    };

    Reg#(UInt#(32)) idx <- mkReg(0);

    let fsm <- mkAutoFSM(
        seq
            action 
                let _ <- x.set_new_config(tagged Valid cfg);
                my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0};
            endaction 
            action 
                x.set_default_config();
                let t <- get_time();
                `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("set_default_config at %0d", t));
            endaction 
            while (idx < 64) seq
                action 
                    let x <- toGet(outputs[0]).get();
                    let t <- get_time();
                    `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("[%0d] output: %0d", t, fshow(x)));
                    idx <= idx + 1;
                endaction 
            endseq 
            test_success();
        endseq
    );
endmodule
