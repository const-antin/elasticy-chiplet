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
import ALU::*;
import UnaryMap::*;

module mkUnarySmokeTest (Test);
    let alu <- mkALU;
    let unary_map <- mkUnaryMap(alu.compute_unary, 0);

    rule fin;
        test_success();
    endrule
endmodule