package PMUFreeList;

import Vector::*;
import Parameters::*;

interface PMUFreeList#(numeric type maxSets);
    method ActionValue#(Maybe#(UInt#(16))) alloc();
    method Action free_set(UInt#(16) set);
    method Action free_safe(UInt#(16) set);
    method Bool is_free(UInt#(16) set);
    method Bool is_empty();
    method UInt#(16) num_free();
endinterface

module mkPMUFreeList(PMUFreeList#(maxSets))
    provisos(Log#(maxSets, logSets), Add#(logSets, _extra, 16));

    Reg#(Bit#(maxSets)) free_bits <- mkReg(~0);
    Reg#(UInt#(16)) rg_num_free <- mkReg(fromInteger(valueOf(maxSets)));

    function UInt#(16) findFirst(Bit#(maxSets) bv);
        UInt#(16) result = fromInteger(valueOf(maxSets));
        for (Integer i = valueOf(maxSets) - 1; i >= 0; i = i - 1)
            if (bv[i] == 1) result = fromInteger(i);
        return result;
    endfunction

    method ActionValue#(Maybe#(UInt#(16))) alloc();
        UInt#(16) idx = findFirst(free_bits);
        if (idx < fromInteger(valueOf(maxSets))) begin
            free_bits <= free_bits & ~(1 << pack(idx));
            rg_num_free <= rg_num_free - 1;
            return tagged Valid idx;
        end else
            return tagged Invalid;
    endmethod

    method Action free_set(UInt#(16) set);
        free_bits <= free_bits | (1 << pack(set));
        rg_num_free <= rg_num_free + 1;
    endmethod

    method Action free_safe(UInt#(16) set);
        if (free_bits[pack(set)] == 0) begin
            free_bits <= free_bits | (1 << pack(set));
            rg_num_free <= rg_num_free + 1;
        end
    endmethod

    method Bool is_free(UInt#(16) set);
        return free_bits[pack(set)] == 1;
    endmethod

    method Bool is_empty();
        return rg_num_free == 0;
    endmethod

    method UInt#(16) num_free();
        return rg_num_free;
    endmethod
endmodule

endpackage
