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


typedef TMul#(3, GRID_N) NUM_IO;
typedef TMul#(GRID_N, GRID_N) NUM_CU;
typedef NUM_CU NUM_MU;
typedef NUM_CU NUM_MMU;
typedef TMul#(GRID_N, TAdd#(GRID_N, 1)) NUM_PMU;
typedef TAdd#(TMul#(2, GRID_N), 1) HETERO_IC_WIDTH;
typedef TAdd#(TMul#(2, GRID_N), 2) HETERO_IC_HEIGHT;

typedef TAdd#(NUM_IO, TAdd#(NUM_CU, TAdd#(NUM_MU, TAdd#(NUM_MMU, NUM_PMU)))) NUM_RESOURCES;
typedef 4  NUM_PAGE_SIZE;
typedef 800 NUM_TOTAL_PAGES;
typedef 5 NUM_COMPUTE_TYPES; // IO, CU, MU, MMU, PMU
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_INSTRUCTIONS;  // Number of instructions that can be stored
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_ENTRIES;  // Preemption table entries (should be >= 5 * MAX_STREAM_IDS_PER_TYPE)

// locationToLinear: map (x,y) to linear index across all types.
// Layout for NxN grid: (2N+1) columns x (2N+2) rows.
//   IO  [0,        3N-1]:       top (y=0, odd x), left (x=0, odd y), bottom (y=2N+1, odd x)
//   MMU [3N,       3N+N^2-1]:   odd x, odd y in center
//   PMU [3N+N^2,   3N+N^2+N(N+1)-1]: even x, odd y + even x at y=2N+1
//   MU  [3N+N^2+N(N+1), ...]:  odd x, even y in center
//   CU  [3N+2N^2+N(N+1), ...]: even x, even y in center
function UInt#(32) locationToLinear(XLoc x, YLoc y);
    Bit#(32) xb = extend(pack(x));
    Bit#(32) yb = extend(pack(y));
    UInt#(32) xv = unpack(xb);
    UInt#(32) yv = unpack(yb);
    UInt#(32) n   = fromInteger(valueOf(GRID_N));
    UInt#(32) n2  = n * n;
    UInt#(32) np1 = n * (n + 1);
    UInt#(32) max_y = 2 * n + 1;
    UInt#(32) base_mmu = 3 * n;
    UInt#(32) base_pmu = base_mmu + n2;
    UInt#(32) base_mu  = base_pmu + np1;
    UInt#(32) base_cu  = base_mu + n2;
    if      (yv == 0)                              return (xv - 1) >> 1;
    else if (xv == 0)                              return n + ((yv - 1) >> 1);
    else if (yv == max_y && xb[0] == 1)            return 2 * n + ((xv - 1) >> 1);
    else if (yb[0] == 1 && xb[0] == 1)             return base_mmu + ((yv - 1) >> 1) * n + ((xv - 1) >> 1);
    else if (yb[0] == 1 && xb[0] == 0)             return base_pmu + ((yv - 1) >> 1) * n + ((xv - 2) >> 1);
    else if (yb[0] == 0 && xb[0] == 1)             return base_mu  + ((yv - 2) >> 1) * n + ((xv - 1) >> 1);
    else                                           return base_cu  + ((yv - 2) >> 1) * n + ((xv - 2) >> 1);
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
module mkUnblockArbiter(Commit_Nto1_IFC#(TMul#(NUM_RESOURCES, NUM_PORTS), StreamID));
    let m <- mkCommit_Nto1_CommitToFIFOF;
    return m;
endmodule