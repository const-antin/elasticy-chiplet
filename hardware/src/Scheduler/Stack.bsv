import Vector::*;
import StmtFSM::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_STACK 0
`define DEBUG_STACK_DISPLAY(args) (`DEBUG_STACK != 0 ? $display args : noAction)

interface Stack#(numeric type depth, type t);
    method Action push(t item);
    method Action pop();
    method t top();
    method Maybe#(t) topMaybe();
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

    method Maybe#(t) topMaybe();
        return stack[0];
    endmethod

    method Bool notFull();
        return !isValid(stack[depth-1]);
    endmethod

    method Bool notEmpty();
        return isValid(stack[0]);
    endmethod
endmodule
