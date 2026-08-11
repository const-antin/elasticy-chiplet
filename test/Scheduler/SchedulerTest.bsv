import Scheduler::*;
import Stack::*;
import Vector::*;
import BuildVector::*;
import FIFO::*;
import ActivityTypes::*;
import Types::*;
import Parameters::*;
import SerDesInstruction::*;
import GetPut::*;
import FIFOF::*;
import DReg::*;
import StmtFSM::*;
import TestBase::*;
import Configs::*;
import Reconfigurable_Any::*;
import HandshakeTypes::*;
import SchedulerImport::*;



module mkSchedulerSmokeTest (Test); 
    let sc = mkIOScheduler(0, 0);
endmodule 
