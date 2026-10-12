package PMUFreeList;

import Vector::*;
import RegFile::*;
import Parameters::*;
import PMUTypes::*;

`ifdef DAM_RUNTIME_KNOBS
// DAM nodes: on-chip sets to use, from DAM_PMU_SETS (0 = all). Memory-system
// experiments shrink capacity at run time instead of rebuilding every node.
import "BDPI" function ActionValue#(Bit#(32)) dam_pmu_sets_limit();
`endif

typedef TAdd#(1, PMU_SET_SZ) PMU_SET_COUNT_SZ;
typedef UInt#(PMU_SET_COUNT_SZ) PMUSetCount;

interface PMUFreeList#(numeric type maxSets);
    method ActionValue#(Maybe#(PMUSetId)) alloc();
    method Action free_set(PMUSetId set);
    method Action free_safe(PMUSetId set);
    method Bool is_free(PMUSetId set);
    method Bool is_empty();
    method PMUSetCount num_free();
    // Sets this list manages (the run-time limit); valid once initialized.
    method PMUSetCount capacity();
    method Bool initialized();
endinterface

module mkPMUFreeList#(Bool runtime_limit)(PMUFreeList#(maxSets))
    provisos(Log#(maxSets, logSets), Add#(logSets, _extra, PMU_SET_SZ),
             Add#(logSets, _count_extra, PMU_SET_COUNT_SZ));

    Integer num_entries = valueOf(maxSets);

    RegFile#(Bit#(logSets), Bit#(logSets)) next_ptr <- mkRegFileFull;
    // Free-state bitmap guarding against double-frees; see VPFreeList.bsv
    // for the failure mode (GH #2).
    RegFile#(Bit#(logSets), Bool) free_map <- mkRegFileFull;
    Reg#(Maybe#(Bit#(logSets))) rg_head <- mkReg(tagged Invalid);
    Reg#(PMUSetCount) rg_num_free <- mkReg(0);

    Reg#(Bool) rg_inited <- mkReg(False);
    Reg#(Bit#(logSets)) rg_init_idx <- mkReg(0);
    // Only the first rg_limit sets enter the list; the rest are never free.
    Reg#(PMUSetCount) rg_limit <- mkReg(fromInteger(num_entries));
`ifdef DAM_RUNTIME_KNOBS
    Reg#(Bool) rg_limit_read <- mkReg(!runtime_limit);
`else
    // Without runtime knobs the compile-time capacity is already known.
    Reg#(Bool) rg_limit_read <- mkReg(True);
`endif

`ifdef DAM_RUNTIME_KNOBS
    rule read_limit (!rg_limit_read);
        let limit <- dam_pmu_sets_limit;
        if (limit > fromInteger(num_entries)) begin
            $display("Error: DAM_PMU_SETS=%0d exceeds the %0d on-chip sets this model was built with", limit, num_entries);
            $finish(1);
        end
        if (limit != 0) rg_limit <= unpack(truncate(limit));
        rg_limit_read <= True;
    endrule
`endif

    rule do_init (!rg_inited && rg_limit_read);
        next_ptr.upd(rg_init_idx, rg_init_idx + 1);
        free_map.upd(rg_init_idx, unpack(zeroExtend(rg_init_idx)) < rg_limit);
        if (rg_init_idx == fromInteger(num_entries - 1)) begin
            rg_inited <= True;
            rg_head <= tagged Valid 0;
            rg_num_free <= rg_limit;
        end
        rg_init_idx <= rg_init_idx + 1;
    endrule

    method ActionValue#(Maybe#(PMUSetId)) alloc() if (rg_inited);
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

    method Action free_set(PMUSetId set) if (rg_inited);
        Bit#(logSets) idx = truncate(pack(set));
        if (!free_map.sub(idx)) begin
            if (rg_head matches tagged Valid .h)
                next_ptr.upd(idx, h);
            rg_head <= tagged Valid idx;
            rg_num_free <= rg_num_free + 1;
            free_map.upd(idx, True);
        end else
            $display("[%0t] PMUFreeList DOUBLE-FREE ignored: set=%0d", $time, idx);
    endmethod

    method Action free_safe(PMUSetId set) if (rg_inited);
        Bit#(logSets) idx = truncate(pack(set));
        if (!free_map.sub(idx)) begin
            if (rg_head matches tagged Valid .h)
                next_ptr.upd(idx, h);
            rg_head <= tagged Valid idx;
            rg_num_free <= rg_num_free + 1;
            free_map.upd(idx, True);
        end else
            $display("[%0t] PMUFreeList DOUBLE-FREE ignored: set=%0d", $time, idx);
    endmethod

    method Bool is_free(PMUSetId set) = free_map.sub(truncate(pack(set)));

    method Bool is_empty() = !isValid(rg_head);

    method PMUSetCount num_free() = rg_num_free;
    method PMUSetCount capacity() = rg_limit;
    method Bool initialized() = rg_inited;
endmodule

(* synthesize *)
module mkPMUOnChipFreeList (PMUFreeList#(SETS));
    let l <- mkPMUFreeList(True);
    return l;
endmodule

(* synthesize *)
module mkPMUOffChipFreeList (PMUFreeList#(OFFCHIP_SETS));
    let l <- mkPMUFreeList(False);
    return l;
endmodule

endpackage
