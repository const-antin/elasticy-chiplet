import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import ConfigReg::*;

`include "src/SCU/Operators/Partition.bsv"

module mkPartitionTest (Test);
    Bit#(4) stage_position = 0;
    let partition <- mkPartition(stage_position);

endmodule
