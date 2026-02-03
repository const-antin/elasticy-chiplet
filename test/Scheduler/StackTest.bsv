import StmtFSM::*;
import TestBase::*;

`include "src/Scheduler/Stack.bsv"

module mkStackTest(Test);
    Stack#(10, Int#(32)) stack <- mkStack(10);
    mkAutoFSM(
        seq
            stack.push(1);
            stack.push(2);
            stack.push(3);
            `DEBUG_STACK_DISPLAY((stack.top()));
            stack.pop();
            `DEBUG_STACK_DISPLAY((stack.top()));
            stack.pop();
            `DEBUG_STACK_DISPLAY((stack.top()));
            stack.pop();
        endseq
    );
endmodule 