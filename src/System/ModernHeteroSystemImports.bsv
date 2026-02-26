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


typedef 19 NUM_RESOURCES;  // 3 IO + 4 Compute + 4 Meta + 4 Matmul + 4 PMU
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

// Layout: 5 columns x 4 rows
// Column 0: p-table at (0,0), IO at (0,1), (0,2), (0,3)
// Column 1: ComputeDirect at (1,0), (1,1), (1,2), (1,3)
// Column 2: Meta at (2,0), (2,1), (2,2), (2,3)
// Column 3: Matmul at (3,0), (3,1), (3,2), (3,3)
// Column 4: PMU at (4,0), (4,1), (4,2), (4,3)
//
// Visual layout:
//
//         1           2              3         4        5
//       ----------------------------------------------------
//   1 | p-table   | ComputeDirect | Meta    | Matmul | PMU
//   2 | IO        | ComputeDirect | Meta    | Matmul | PMU
//   3 | IO        | ComputeDirect | Meta    | Matmul | PMU
//   4 | IO        | ComputeDirect | Meta    | Matmul | PMU

// Preemption table locationToLinear: map (x,y) to linear index across all types
// IO: (0,1)->0, (0,2)->1, (0,3)->2
// ComputeDirect: (1,0)->3, (1,1)->4, (1,2)->5, (1,3)->6
// Meta: (2,0)->7, (2,1)->8, (2,2)->9, (2,3)->10
// Matmul: (3,0)->11, (3,1)->12, (3,2)->13, (3,3)->14
// PMU: (4,0)->15, (4,1)->16, (4,2)->17, (4,3)->18
function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    if (x_val == 0) begin
        // IO units: y=1->0, y=2->1, y=3->2
        return y_val - 1;
    end else if (x_val == 1) begin
        // ComputeDirect: y=0->3, y=1->4, y=2->5, y=3->6
        return 3 + y_val;
    end else if (x_val == 2) begin
        // Meta: y=0->7, y=1->8, y=2->9, y=3->10
        return 7 + y_val;
    end else if (x_val == 3) begin
        // Matmul: y=0->11, y=1->12, y=2->13, y=3->14
        return 11 + y_val;
    end else begin // x_val == 4
        // PMU: y=0->15, y=1->16, y=2->17, y=3->18
        return 15 + y_val;
    end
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
module mkInterconnect_ModernHeteroSystem#(Bit#(4) port_id) (InterconnectIfc#(5, 4));
    let i <- mkInterconnect(valueOf(INTERCONNECT_CREDIT_SLOTS), port_id);
    return i;
endmodule

(* synthesize *)
module mkVCInterconnect_ModernHeteroSystem(VCInterconnectIfc#(5, 4, NUM_PORTS));
    let i <- mkTiledVCInterconnect5x4(valueOf(INTERCONNECT_CREDIT_SLOTS));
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