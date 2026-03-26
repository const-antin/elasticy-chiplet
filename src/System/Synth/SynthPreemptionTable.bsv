package SynthPreemptionTable;

import Vector::*;
import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import PagedPreemptionTable::*;
import DynamicPagedPreemptionTable::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkHeteroPreemptionTableSingle(PagedPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES));
    let p <- mkDynamicPagedPreemptionTable(locationToLinear);
    return p;
endmodule

(* synthesize *)
module mkHeteroPreemptionTable(PagedMultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES, NUM_PORTS));
    Vector#(NUM_PORTS, PagedPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES)) pts <- replicateM(mkHeteroPreemptionTableSingle);

    function get_preempt_request(x);
        PagedPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES) y = x;
        return y.preempt_request;
    endfunction
    function get_preempt_request_fwd(x);
        PagedPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES) y = x;
        return y.preempt_request_fwd;
    endfunction
    function get_from_preempt_maybe(x);
        PagedPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES) y = x;
        return y.from_preempt_maybe;
    endfunction
    function get_from_preempt(x);
        PagedPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES) y = x;
        return y.from_preempt;
    endfunction
    function get_into_preempt(x);
        PagedPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES) y = x;
        return y.into_preempt;
    endfunction

    interface preempt_request    = map(get_preempt_request, pts);
    interface preempt_request_fwd = map(get_preempt_request_fwd, pts);
    interface from_preempt_maybe = map(get_from_preempt_maybe, pts);
    interface from_preempt       = map(get_from_preempt, pts);
    interface into_preempt       = map(get_into_preempt, pts);

    method Bool is_initialized();
        function Bool is_not_init(PagedPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES) x);
            return !x.is_initialized();
        endfunction
        Vector#(NUM_PORTS, Bool) not_init = map(is_not_init, pts);
        function Bool is_false(Bool x) = !x;
        return all(is_false, not_init);
    endmethod
endmodule

endpackage
