import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import ReconfigurableScalarUnit::*;
import Reconfigurable_Any::*;
import GetPut::*;
import TestBase::*;

module mkUnaryTest (Test);
    // 2. Since mkUnaryMap expects Vector FIFOs, wrap the scalar FIFOs as Vector
    let input_fifo <- replicateM(mkFIFOF);
    let output_fifo <- replicateM(mkFIFOF);
    Reg#(SelectedCU) selected_cu <- mkReg(UnaryMap_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let alu <- mkALU;

    let unary_map <- mkReconfigurableComputeUnit(
        input_fifo,
        output_fifo,
        my_id,
        0
    );

    // Smoke test: build successfully and exit quickly.
    mkAutoFSM(
        seq
            repeat(10) noAction();
            test_success();
        endseq
    );
endmodule