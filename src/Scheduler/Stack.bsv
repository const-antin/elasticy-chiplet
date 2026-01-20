import Vector::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_STACK
    `define DEBUG_STACK_DISPLAY(args) $display args
`else
    `define DEBUG_STACK_DISPLAY(args) if (False) $display args
`endif

interface Stack#(numeric type depth, type t);
    method Action push(t item);
    method Action pop();
    method t top();
    method Bool notFull();
    method Bool notEmpty();
endinterface 

module mkStack#(Integer depth) (Stack#(depth, t)) provisos (Bits#(t, a__));
    Reg#(Vector#(depth, Maybe#(t))) stack <- mkReg(replicate(tagged Invalid));

    method Action push(t item) if (stack[depth-1] matches tagged Invalid);
        stack <= shiftInAt0(stack, tagged Valid item);
    endmethod

    method Action pop() if (stack[0] matches tagged Valid .item);
        stack <= shiftInAtN(stack, tagged Invalid);
    endmethod

    method t top() if (stack[0] matches tagged Valid .item);
        return item;
    endmethod

    method Bool notFull();
        return !isValid(stack[depth-1]);
    endmethod

    method Bool notEmpty();
        return isValid(stack[0]);
    endmethod
endmodule

module mkStackTest(Empty);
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

