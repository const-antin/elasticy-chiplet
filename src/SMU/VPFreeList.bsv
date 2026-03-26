package VPFreeList;

import Vector::*;
import Parameters::*;
import PMUTypes::*;

typedef TAdd#(1, VP_SZ) VP_COUNT_SZ;
typedef UInt#(VP_COUNT_SZ) VPCount;

interface VPFreeListIfc#(numeric type maxVPs);
    method ActionValue#(Maybe#(VirtualPointer)) alloc();
    method Action free_set(VirtualPointer vp);
    method Action free_safe(VirtualPointer vp);
    method Bool is_free(VirtualPointer vp);
    method Bool is_empty();
    method VPCount num_free();
endinterface

module mkVPFreeList(VPFreeListIfc#(maxVPs))
    provisos(Log#(maxVPs, logVPs), Add#(logVPs, _extra, VP_SZ));

    Reg#(Bit#(maxVPs)) free_bits <- mkReg(~0);
    Reg#(VPCount) rg_num_free <- mkReg(fromInteger(valueOf(maxVPs)));

    function Bool isTrue(Bool b) = b;

    method ActionValue#(Maybe#(VirtualPointer)) alloc();
        Vector#(maxVPs, Bool) v = unpack(free_bits);
        let maybeIdx = findIndex(isTrue, v);
        if (maybeIdx matches tagged Valid .i) begin
            VirtualPointer idx = unpack(zeroExtend(pack(i)));
            free_bits <= free_bits & ~(1 << pack(idx));
            rg_num_free <= rg_num_free - 1;
            return tagged Valid idx;
        end else
            return tagged Invalid;
    endmethod

    method Action free_set(VirtualPointer vp);
        free_bits <= free_bits | (1 << pack(vp));
        rg_num_free <= rg_num_free + 1;
    endmethod

    method Action free_safe(VirtualPointer vp);
        if (free_bits[pack(vp)] == 0) begin
            free_bits <= free_bits | (1 << pack(vp));
            rg_num_free <= rg_num_free + 1;
        end
    endmethod

    method Bool is_free(VirtualPointer vp);
        return free_bits[pack(vp)] == 1;
    endmethod

    method Bool is_empty();
        return rg_num_free == 0;
    endmethod

    method VPCount num_free();
        return rg_num_free;
    endmethod
endmodule

(* synthesize *)
module mkPMUVPFreeList (VPFreeListIfc#(TOTAL_VP_SPACE));
    let l <- mkVPFreeList;
    return l;
endmodule

endpackage
