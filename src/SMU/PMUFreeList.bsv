package PMUFreeList;

import Vector::*;
import Parameters::*;
import PMUTypes::*;

typedef TAdd#(1, PMU_SET_SZ) PMU_SET_COUNT_SZ;
typedef UInt#(PMU_SET_COUNT_SZ) PMUSetCount;

interface PMUFreeList#(numeric type maxSets);
    method ActionValue#(Maybe#(PMUSetId)) alloc();
    method Action free_set(PMUSetId set);
    method Action free_safe(PMUSetId set);
    method Bool is_free(PMUSetId set);
    method Bool is_empty();
    method PMUSetCount num_free();
endinterface

module mkPMUFreeList(PMUFreeList#(maxSets))
    provisos(Log#(maxSets, logSets), Add#(logSets, _extra, PMU_SET_SZ));

    Reg#(Bit#(maxSets)) free_bits <- mkReg(~0);
    Reg#(PMUSetCount) rg_num_free <- mkReg(fromInteger(valueOf(maxSets)));

    function Bool isTrue(Bool b) = b;

    method ActionValue#(Maybe#(PMUSetId)) alloc();
        Vector#(maxSets, Bool) v = unpack(free_bits);
        let maybeIdx = findIndex(isTrue, v);
        if (maybeIdx matches tagged Valid .i) begin
            PMUSetId idx = unpack(zeroExtend(pack(i)));
            free_bits <= free_bits & ~(1 << pack(idx));
            rg_num_free <= rg_num_free - 1;
            return tagged Valid idx;
        end else
            return tagged Invalid;
    endmethod

    method Action free_set(PMUSetId set);
        free_bits <= free_bits | (1 << pack(set));
        rg_num_free <= rg_num_free + 1;
    endmethod

    method Action free_safe(PMUSetId set);
        if (free_bits[pack(set)] == 0) begin
            free_bits <= free_bits | (1 << pack(set));
            rg_num_free <= rg_num_free + 1;
        end
    endmethod

    method Bool is_free(PMUSetId set);
        return free_bits[pack(set)] == 1;
    endmethod

    method Bool is_empty();
        return rg_num_free == 0;
    endmethod

    method PMUSetCount num_free();
        return rg_num_free;
    endmethod
endmodule

(* synthesize *)
module mkPMUOnChipFreeList (PMUFreeList#(SETS));
    let l <- mkPMUFreeList;
    return l;
endmodule

(* synthesize *)
module mkPMUOffChipFreeList (PMUFreeList#(OFFCHIP_SETS));
    let l <- mkPMUFreeList;
    return l;
endmodule

endpackage
