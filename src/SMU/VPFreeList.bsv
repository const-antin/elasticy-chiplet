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

    Integer num_entries = valueOf(maxVPs);

    Reg#(Bit#(maxVPs)) rg_bitmap <- mkReg(0);
    Reg#(VPCount) rg_num_free <- mkReg(0);

    Reg#(Bool) rg_inited <- mkReg(False);

    rule do_init (!rg_inited);
        Bit#(maxVPs) all_ones = (1 << fromInteger(num_entries)) - 1;
        rg_bitmap <= all_ones;
        rg_num_free <= fromInteger(num_entries);
        rg_inited <= True;
    endrule

    method ActionValue#(Maybe#(VirtualPointer)) alloc() if (rg_inited);
        let bm = rg_bitmap;
        if (bm != 0) begin
            // Lowest set bit: bm & (~bm + 1)
            Bit#(maxVPs) lowest = bm & (~bm + 1);
            rg_bitmap <= bm & ~lowest;
            rg_num_free <= rg_num_free - 1;

            // Encode the one-hot to binary index
            Bit#(logVPs) idx = 0;
            for (Integer b = 0; b < valueOf(logVPs); b = b + 1) begin
                // Bit b of the index is 1 iff any set bit in `lowest`
                // has bit b set in its position number.
                Bit#(maxVPs) mask = 0;
                for (Integer j = 0; j < num_entries; j = j + 1)
                    if ((j / (2 ** b)) % 2 == 1) mask[j] = 1;
                if ((lowest & mask) != 0) idx[b] = 1;
            end

            return tagged Valid unpack(zeroExtend(idx));
        end else
            return tagged Invalid;
    endmethod

    method Action free_set(VirtualPointer vp) if (rg_inited);
        Bit#(logVPs) idx = truncate(pack(vp));
        rg_bitmap <= rg_bitmap | (1 << idx);
        rg_num_free <= rg_num_free + 1;
    endmethod

    method Action free_safe(VirtualPointer vp) if (rg_inited);
        Bit#(logVPs) idx = truncate(pack(vp));
        rg_bitmap <= rg_bitmap | (1 << idx);
        rg_num_free <= rg_num_free + 1;
    endmethod

    method Bool is_free(VirtualPointer vp);
        Bit#(logVPs) idx = truncate(pack(vp));
        return rg_bitmap[idx] == 1;
    endmethod

    method Bool is_empty() = (rg_num_free == 0);
    method VPCount num_free() = rg_num_free;
endmodule

(* synthesize *)
module mkPMUVPFreeList (VPFreeListIfc#(TOTAL_VP_SPACE));
    let l <- mkVPFreeList;
    return l;
endmodule

endpackage
