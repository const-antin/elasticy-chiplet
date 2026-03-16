import Interconnect::*;
import VCInterconnect::*;
import VCInterconnectTiled::*;
import Scheduler::*;
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import PreemptionTable::*;
import PagedPreemptionTable::*;
import DynamicPagedPreemptionTable::*;
import FIFOF::*;
import ActivityTypes::*;
import Configs::*;
import Reconfigurable_META_CHAIN_3::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_IO_3META::*;
import Routing::*;
import SpecialFIFOs::*;
import FIFONto1::*;
import Connectable::*;
import StmtFSM::*;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import GetPut::*;
import DReg::*;
import ConfigReg::*;
import Parameters::*;
import CommitToFIFO::*;
import CommitIfc::*;
import HandshakeTypes::*;
import SchedulerToPreemptionTypes::*;


typedef 24 NUM_RESOURCES;  // 6 IO + 4 MMU + 6 PMU + 4 MU + 4 CU
typedef 4  NUM_PAGE_SIZE;          // elements per page
typedef 800 NUM_TOTAL_PAGES;       // shared page pool (800 * 4 = 3200 total element slots)
typedef 20 MAX_STREAM_IDS_PER_TYPE;  // Maximum stream IDs per compute type (IO, CU, MU, MMU, PMU)
typedef 5 NUM_COMPUTE_TYPES; // IO, CU, MU, MMU, PMU
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_INSTRUCTIONS;  // Number of instructions that can be stored
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_ENTRIES;  // Preemption table entries (should be >= 5 * MAX_STREAM_IDS_PER_TYPE)

(* synthesize *)
module mkInstructionDecoder_AnyGroupConfig_NUM_INSTRUCTIONS(InstructionDecoder#(AnyGroupConfig, NUM_INSTRUCTIONS));
    let d <- mkInstructionDecoder;
    return d;
endmodule

// Layout: 5 columns x 6 rows
//
//          x=0        x=1    x=2     x=3    x=4
//   y=0 | P-Table  | IO   |  --   | IO   |  --
//   y=1 | IO       | MMU  | PMU   | MMU  | PMU
//   y=2 |  --      | MU   | CU    | MU   | CU
//   y=3 | IO       | MMU  | PMU   | MMU  | PMU
//   y=4 |  --      | MU   | CU    | MU   | CU
//   y=5 |  --      | IO   | PMU   | IO   | PMU
//
// PMUs form a 2x3 neighbor grid (NUM_PMUS_X=2, NUM_PMUS_Y=3).
//
// locationToLinear: map (x,y) to linear index across all types
// IO:  (1,0)->0  (3,0)->1  (0,1)->2  (0,3)->3  (1,5)->4  (3,5)->5
// MMU: (1,1)->6  (3,1)->7  (1,3)->8  (3,3)->9
// PMU: (2,1)->10 (4,1)->11 (2,3)->12 (4,3)->13 (2,5)->14 (4,5)->15
// MU:  (1,2)->16 (3,2)->17 (1,4)->18 (3,4)->19
// CU:  (2,2)->20 (4,2)->21 (2,4)->22 (4,4)->23
function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) xv = extend(unpack(pack(x)));
    UInt#(32) yv = extend(unpack(pack(y)));
    if      (xv == 1 && yv == 0) return 0;
    else if (xv == 3 && yv == 0) return 1;
    else if (xv == 0 && yv == 1) return 2;
    else if (xv == 0 && yv == 3) return 3;
    else if (xv == 1 && yv == 5) return 4;
    else if (xv == 3 && yv == 5) return 5;
    else if (xv == 1 && yv == 1) return 6;
    else if (xv == 3 && yv == 1) return 7;
    else if (xv == 1 && yv == 3) return 8;
    else if (xv == 3 && yv == 3) return 9;
    else if (xv == 2 && yv == 1) return 10;
    else if (xv == 4 && yv == 1) return 11;
    else if (xv == 2 && yv == 3) return 12;
    else if (xv == 4 && yv == 3) return 13;
    else if (xv == 2 && yv == 5) return 14;
    else if (xv == 4 && yv == 5) return 15;
    else if (xv == 1 && yv == 2) return 16;
    else if (xv == 3 && yv == 2) return 17;
    else if (xv == 1 && yv == 4) return 18;
    else if (xv == 3 && yv == 4) return 19;
    else if (xv == 2 && yv == 2) return 20;
    else if (xv == 4 && yv == 2) return 21;
    else if (xv == 2 && yv == 4) return 22;
    else if (xv == 4 && yv == 4) return 23;
    else return 0;
endfunction

function UInt#(TLog#(NUM_ENTRIES)) idToStorageLocation(GlobalPortID x);
    // Account for compute_type to avoid collisions between different compute types
    // Use offsets based on MAX_STREAM_IDS_PER_TYPE
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    UInt#(32) base_offset = case (x.sid.compute_type) matches
        ComputeType_IO: return 0;
        ComputeType_CU: return max_per_type;
        ComputeType_MU: return 2 * max_per_type;
        ComputeType_MMU: return 3 * max_per_type;
        ComputeType_PMU: return 4 * max_per_type;
        default: return 0;
    endcase;
    return truncate(base_offset + extend(x.sid.id));
endfunction

function GlobalPortID storageLocationToId(UInt#(TLog#(NUM_ENTRIES)) x);
    // Reverse mapping - determine compute_type from storage location
    UInt#(32) loc = extend(x);
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    ComputeType ct = (loc < max_per_type) ? ComputeType_IO :
                     (loc < 2 * max_per_type) ? ComputeType_CU :
                     (loc < 3 * max_per_type) ? ComputeType_MU :
                     (loc < 4 * max_per_type) ? ComputeType_MMU : ComputeType_PMU;
    UInt#(32) base_offset = (loc < max_per_type) ? 0 :
                            (loc < 2 * max_per_type) ? max_per_type :
                            (loc < 3 * max_per_type) ? 2 * max_per_type :
                            (loc < 4 * max_per_type) ? 3 * max_per_type : 4 * max_per_type;
    return GlobalPortID {sid: StreamID {id: truncate(loc - base_offset), compute_type: ct}, pid: 0};
endfunction

(* synthesize *)
module mkHeteroPreemptionTableSingle(PagedPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES));
    let p <- mkDynamicPagedPreemptionTable(locationToLinear);
    return p;
endmodule

(* synthesize *)
module mkHeteroPreemptionTable(PagedMultiPortPreemptionTable_IFC#(NUM_ENTRIES, NUM_TOTAL_PAGES, NUM_PAGE_SIZE, NUM_RESOURCES, NUM_PORTS));
    // Use separately-synthesized single-port instances to break elaboration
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

(* synthesize *)
module mkVCInterconnect_ModernHeteroSystem(VCInterconnectIfc#(5, 6, NUM_PORTS));
    let i <- mkVCInterconnect(valueOf(INTERCONNECT_CREDIT_SLOTS));
    return i;
endmodule

(* synthesize *)
module mkUnblockArbiter(Commit_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID));
    let m <- mkCommit_Nto1_CommitToFIFOF;
    return m;
endmodule

(* synthesize *)
module mkSchedulerToPreemptionArbiter(Commit_Nto1_IFC#(5, SchedulerToPreemption));
    let m <- mkCommit_Nto1_CommitToFIFOF;
    return m;
endmodule

(* synthesize *)
module mkSchedulerToPreemptionWithDestArbiter(Commit_Nto1_IFC#(5, SchedulerToPreemptionWithDest));
    let m <- mkCommit_Nto1_CommitToFIFOF;
    return m;
endmodule

(* synthesize *)
module mkInvalidationArbiter(Commit_Nto1_IFC#(5, GlobalPortID));
    let m <- mkCommit_Nto1_CommitToFIFOF;
    return m;
endmodule