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


typedef 80 NUM_RESOURCES;  // 12 IO + 16 MMU + 20 PMU + 16 MU + 16 CU
typedef 4  NUM_PAGE_SIZE;          // elements per page
typedef 800 NUM_TOTAL_PAGES;       // shared page pool (800 * 4 = 3200 total element slots)
typedef 5 NUM_COMPUTE_TYPES; // IO, CU, MU, MMU, PMU
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_INSTRUCTIONS;  // Number of instructions that can be stored
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_ENTRIES;  // Preemption table entries (should be >= 5 * MAX_STREAM_IDS_PER_TYPE)

(* synthesize *)
module mkInstructionDecoder_AnyGroupConfig_NUM_INSTRUCTIONS(InstructionDecoder#(AnyGroupConfig, NUM_INSTRUCTIONS));
    let d <- mkInstructionDecoder;
    return d;
endmodule

// Layout: 9 columns x 10 rows (4x4 chunk-cell grid)
//
//          x=0       x=1    x=2    x=3    x=4    x=5    x=6    x=7    x=8
//   y=0 | P-Table | IO   |  --  | IO   |  --  | IO   |  --  | IO   |  --
//   y=1 | IO      | MMU  | PMU  | MMU  | PMU  | MMU  | PMU  | MMU  | PMU
//   y=2 |  --     | MU   | CU   | MU   | CU   | MU   | CU   | MU   | CU
//   y=3 | IO      | MMU  | PMU  | MMU  | PMU  | MMU  | PMU  | MMU  | PMU
//   y=4 |  --     | MU   | CU   | MU   | CU   | MU   | CU   | MU   | CU
//   y=5 | IO      | MMU  | PMU  | MMU  | PMU  | MMU  | PMU  | MMU  | PMU
//   y=6 |  --     | MU   | CU   | MU   | CU   | MU   | CU   | MU   | CU
//   y=7 | IO      | MMU  | PMU  | MMU  | PMU  | MMU  | PMU  | MMU  | PMU
//   y=8 |  --     | MU   | CU   | MU   | CU   | MU   | CU   | MU   | CU
//   y=9 |  --     | IO   | PMU  | IO   | PMU  | IO   | PMU  | IO   | PMU
//
// PMUs form a 4x5 neighbor grid (NUM_PMUS_X=4, NUM_PMUS_Y=5).
//
// locationToLinear: map (x,y) to linear index across all types
// IO  (0..11):  top (y=0, odd x), left (x=0, odd y), bottom (y=9, odd x)
// MMU (12..27): odd x, odd y in center
// PMU (28..47): even x, odd y in center + even x at y=9
// MU  (48..63): odd x, even y in center
// CU  (64..79): even x, even y in center
function UInt#(32) locationToLinear(XLoc x, YLoc y);
    Bit#(32) xb = extend(pack(x));
    Bit#(32) yb = extend(pack(y));
    UInt#(32) xv = unpack(xb);
    UInt#(32) yv = unpack(yb);
    if      (yv == 0)                        return (xv - 1) >> 1;
    else if (xv == 0)                        return 4 + ((yv - 1) >> 1);
    else if (yv == 9 && xb[0] == 1)          return 8 + ((xv - 1) >> 1);
    else if (yb[0] == 1 && xb[0] == 1)       return 12 + ((yv - 1) >> 1) * 4 + ((xv - 1) >> 1);
    else if (yb[0] == 1 && xb[0] == 0)       return 28 + ((yv - 1) >> 1) * 4 + ((xv - 2) >> 1);
    else if (yb[0] == 0 && xb[0] == 1)       return 48 + ((yv - 2) >> 1) * 4 + ((xv - 1) >> 1);
    else                                     return 64 + ((yv - 2) >> 1) * 4 + ((xv - 2) >> 1);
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
module mkVCInterconnect_ModernHeteroSystem(VCInterconnectIfc#(9, 10, NUM_PORTS));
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