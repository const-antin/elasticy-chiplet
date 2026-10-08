package VPFreeList;

import RegFile::*;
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

    RegFile#(Bit#(logVPs), Bit#(logVPs)) next_ptr <- mkRegFile(0, fromInteger(num_entries - 1));
    // Free-state bitmap: True = in the freelist. Guards free_safe against
    // double-frees, which corrupt the intrusive list (the same vp ends up
    // allocated to two live pages, and v2p aliasing then cross-links VP
    // chains -- GH #2's 3.6M-cycle wedge; a double-free of the current head
    // even makes next_ptr[h]=h, so alloc returns h forever).
    RegFile#(Bit#(logVPs), Bool) free_map <- mkRegFile(0, fromInteger(num_entries - 1));
    Reg#(Maybe#(Bit#(logVPs))) rg_head <- mkReg(tagged Invalid);
    Reg#(VPCount) rg_num_free <- mkReg(0);

    Reg#(Bool) rg_inited <- mkReg(False);
    Reg#(Bit#(logVPs)) rg_init_idx <- mkReg(0);

    rule do_init (!rg_inited);
        next_ptr.upd(rg_init_idx, rg_init_idx + 1);
        free_map.upd(rg_init_idx, True);
        if (rg_init_idx == fromInteger(num_entries - 1)) begin
            rg_inited <= True;
            rg_head <= tagged Valid 0;
            rg_num_free <= fromInteger(num_entries);
        end
        rg_init_idx <= rg_init_idx + 1;
    endrule

    method ActionValue#(Maybe#(VirtualPointer)) alloc() if (rg_inited);
        if (rg_head matches tagged Valid .h) begin
            if (rg_num_free > 1)
                rg_head <= tagged Valid next_ptr.sub(h);
            else
                rg_head <= tagged Invalid;
            rg_num_free <= rg_num_free - 1;
            free_map.upd(h, False);
            return tagged Valid unpack(zeroExtend(h));
        end else
            return tagged Invalid;
    endmethod

    method Action free_set(VirtualPointer vp) if (rg_inited);
        Bit#(logVPs) idx = truncate(pack(vp));
        if (!free_map.sub(idx)) begin
            if (rg_head matches tagged Valid .h)
                next_ptr.upd(idx, h);
            rg_head <= tagged Valid idx;
            rg_num_free <= rg_num_free + 1;
            free_map.upd(idx, True);
        end else
            $display("[%0t] VPFreeList DOUBLE-FREE ignored: vp=%0d", $time, idx);
    endmethod

    method Action free_safe(VirtualPointer vp) if (rg_inited);
        Bit#(logVPs) idx = truncate(pack(vp));
        if (!free_map.sub(idx)) begin
            if (rg_head matches tagged Valid .h)
                next_ptr.upd(idx, h);
            rg_head <= tagged Valid idx;
            rg_num_free <= rg_num_free + 1;
            free_map.upd(idx, True);
        end else
            $display("[%0t] VPFreeList DOUBLE-FREE ignored: vp=%0d", $time, idx);
    endmethod

    method Bool is_free(VirtualPointer vp) = free_map.sub(truncate(pack(vp)));

    method Bool is_empty() = !isValid(rg_head);
    method VPCount num_free() = rg_num_free;
endmodule

(* synthesize *)
module mkPMUVPFreeList (VPFreeListIfc#(TOTAL_VP_SPACE));
    let l <- mkVPFreeList;
    return l;
endmodule

endpackage
