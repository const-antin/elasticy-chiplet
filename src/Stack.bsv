import Vector::*;
import StmtFSM::*;

interface Stack#(numeric type depth, type t);
    method Action push(t item);
    method Action pop();
    method t top();
    method Bool notFull();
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
endmodule

module mkStackTest(Empty);
    Stack#(10, Int#(32)) stack <- mkStack(10);
    mkAutoFSM(
        seq
            stack.push(1);
            stack.push(2);
            stack.push(3);
            $display(stack.top());
            stack.pop();
            $display(stack.top());
            stack.pop();
            $display(stack.top());
            stack.pop();
        endseq
    );
endmodule 

