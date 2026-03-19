import Vector::*;
import RegFile::*;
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
    method Maybe#(t) topMaybe();
    method Bool notFull();
    method Bool notEmpty();
endinterface 

module mkStack#(Integer depth) (Stack#(depth, t)) provisos (Bits#(t, a__), Add#(1, b__, depth));
    RegFile#(UInt#(TLog#(depth)), t) storage <- mkRegFileFull;
    Reg#(UInt#(TLog#(depth))) sp <- mkReg(0);
    Reg#(Bool) empty <- mkReg(True);

    method Action push(t item) if (empty || sp < fromInteger(depth - 1));
        if (empty) begin
            storage.upd(0, item);
            sp <= 0;
        end else begin
            storage.upd(sp + 1, item);
            sp <= sp + 1;
        end
        empty <= False;
    endmethod

    method Action pop() if (!empty);
        if (sp == 0)
            empty <= True;
        else
            sp <= sp - 1;
    endmethod

    method t top() if (!empty);
        return storage.sub(sp);
    endmethod

    method Maybe#(t) topMaybe();
        if (empty) return tagged Invalid;
        else return tagged Valid storage.sub(sp);
    endmethod

    method Bool notFull();
        return empty || sp < fromInteger(depth - 1);
    endmethod

    method Bool notEmpty();
        return !empty;
    endmethod
endmodule
