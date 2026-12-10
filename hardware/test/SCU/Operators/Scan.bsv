
import Types::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import CommitIfc::*;
import Configs::*;
import TestBase::*;

`include "src/SCU/Operators/Scan.bsv"

module mkScanSmokeTest (Test);
    let s <- mkScan(0);

    rule fin;
        `DEBUG_SCAN_DISPLAY(("SUCCESS"));
        test_success();
    endrule 
endmodule