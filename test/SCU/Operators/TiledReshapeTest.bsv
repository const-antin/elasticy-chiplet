import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import TestBase::*;

`include "src/SCU/Operators/TiledReshape.bsv"

module mkTiledReshapeSmokeTest (Test);
    let tiledreshape <- mkTiledReshape(0);

    rule fin;
        test_success();
    endrule 
endmodule