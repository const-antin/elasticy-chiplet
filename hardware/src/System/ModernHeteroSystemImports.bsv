`include "ChipletIO.bsvh"
import Types::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import Parameters::*;
`ifdef NODE_LAYOUT
import NodeLayout::*;
`endif

`ifdef NODE_LAYOUT
// Unit counts come from the design's tile map rather than from GRID_N, because
// a node may be an interior slice of a larger chip: no IO units, no blank
// routers, and a PMU count that is not NUM_PMUS_X*NUM_PMUS_Y by construction.
typedef LAYOUT_NUM_IO  NUM_IO;
typedef LAYOUT_NUM_CU  NUM_CU;
typedef LAYOUT_NUM_MU  NUM_MU;
typedef LAYOUT_NUM_MMU NUM_MMU;
typedef LAYOUT_NUM_PMU NUM_PMU;
`else
typedef TMul#(3, GRID_N) NUM_IO;
typedef TMul#(GRID_N, GRID_N) NUM_LOCAL_CU;
typedef NUM_LOCAL_CU NUM_CU;
typedef 0 NUM_MU;
typedef NUM_LOCAL_CU NUM_MMU;
typedef TMul#(NUM_PMUS_X, NUM_PMUS_Y) NUM_PMU;
`endif
// Off-chip bandwidth (credits): tune refill + bucket caps; SMU batching via burst/tile costs.
`ifdef CHIPLET_IO_PMU
`ifndef NODE_LAYOUT
typedef TAdd#(NUM_IO, TAdd#(NUM_PMU, TMul#(3, NUM_MMU))) NUM_SPILL_ENDPOINTS;
`else
typedef LAYOUT_NUM_NEIGHBOR_ENDPOINTS NUM_SPILL_ENDPOINTS;
`endif
`else
typedef TAdd#(NUM_PMU, TMul#(3, NUM_MMU)) NUM_SPILL_ENDPOINTS;
`endif
// Embedded buffers share one fair credit client per MMU group.
typedef TAdd#(NUM_IO, TAdd#(NUM_PMU, NUM_MMU)) OFFCHIP_ENDPOINT_CLIENTS;
`ifdef USE_CACHE_MEMORY
`ifdef NODE_LAYOUT
`ifndef CACHE_LOCAL_L2
// Under NODE_LAYOUT the shared L2 lives in its own node and registers as a
// client there, so this node adds no slot for it. The per-endpoint slots stay
// allocated even though cache-backed endpoints never want credit, so that the
// DAM external pool's (node, client) flattening is identical for both backends.
typedef OFFCHIP_ENDPOINT_CLIENTS OFFCHIP_CREDIT_CLIENTS;
`else
// Single-node design: the node is the chip, so it owns the L2 and needs its slot.
typedef TAdd#(OFFCHIP_ENDPOINT_CLIENTS, 1) OFFCHIP_CREDIT_CLIENTS;
`endif
`else
// Whole-chip build: mkL2Subsystem is local and takes the slot after the MMUs.
typedef TAdd#(OFFCHIP_ENDPOINT_CLIENTS, 1) OFFCHIP_CREDIT_CLIENTS;
`endif
`else
typedef OFFCHIP_ENDPOINT_CLIENTS OFFCHIP_CREDIT_CLIENTS;
`endif
// Local memory read limit: one credit is one tile request. Keep the bucket
// equal to the refill so idle cycles cannot accumulate a larger burst.
`ifndef LOCAL_MEMORY_READ_TILES_PER_CYCLE
`define LOCAL_MEMORY_READ_TILES_PER_CYCLE 2
`endif
typedef `LOCAL_MEMORY_READ_TILES_PER_CYCLE OFFCHIP_READ_REFILL_PER_CYCLE;
typedef 1 OFFCHIP_WRITE_REFILL_PER_CYCLE;
typedef `LOCAL_MEMORY_READ_TILES_PER_CYCLE OFFCHIP_READ_BUCKET_MAX;
typedef 1 OFFCHIP_WRITE_BUCKET_MAX;
// Credits consumed per SMU off-chip read burst start.
typedef 1 OFFCHIP_READ_BURST_CREDITS;
typedef 1 OFFCHIP_WRITE_OC_TILE_CREDITS;
`ifdef NODE_LAYOUT
typedef LAYOUT_IC_WIDTH  HETERO_IC_WIDTH;
typedef LAYOUT_IC_HEIGHT HETERO_IC_HEIGHT;
`else
`ifdef HYBRID_HIERARCHICAL
typedef TAdd#(TMul#(2, GRID_N), 2) HETERO_IC_WIDTH;
`else
typedef TAdd#(TMul#(2, GRID_N), 1) HETERO_IC_WIDTH;
`endif
typedef TAdd#(TMul#(2, GRID_N), 2) HETERO_IC_HEIGHT;
`endif

// Total absolute-coordinate extent of the multi-chip grid (CHIPS_X x CHIPS_Y tiles).
typedef TMul#(CHIPS_X, HETERO_IC_WIDTH)  TOTAL_IC_WIDTH;
typedef TMul#(CHIPS_Y, HETERO_IC_HEIGHT) TOTAL_IC_HEIGHT;

typedef TAdd#(NUM_IO, TAdd#(NUM_CU, TAdd#(NUM_MMU, NUM_PMU))) NUM_LOCAL_RESOURCES;
`ifdef HYBRID_HIERARCHICAL
typedef TAdd#(NUM_LOCAL_RESOURCES,1) NUM_RESOURCES;
`else
typedef NUM_LOCAL_RESOURCES NUM_RESOURCES;
`endif
typedef 4  NUM_PAGE_SIZE;
typedef 800 NUM_TOTAL_PAGES;
typedef 6 NUM_COMPUTE_TYPES; // IO, CU, MU, MMU, PMU, COMM
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_INSTRUCTIONS;  // Number of instructions that can be stored
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_ENTRIES;  // Preemption table entries (should be >= 5 * MAX_STREAM_IDS_PER_TYPE)

function XLoc to_xloc(XLoc t) = t;
function YLoc to_yloc(YLoc t) = t;

`ifndef NODE_LAYOUT
// Grid scale and per-resource coordinates for the GRID_N-derived fabric. Under
// NODE_LAYOUT these are replaced by the generated per-node tables, which the
// system module reads directly; nothing outside that module uses them.
Integer n = valueOf(GRID_N);

function XLoc io_x(UInt#(TLog#(NUM_IO)) i);
    if (i < fromInteger(n)) return extend(i) + extend(i) + 1;
    else if (i < fromInteger(n) + fromInteger(n)) return 0;
    else begin XLoc d = extend(i) - fromInteger(n) - fromInteger(n); return d + d + 1; end
endfunction
function YLoc io_y(UInt#(TLog#(NUM_IO)) i);
    if (i < fromInteger(n)) return 0;
    else if (i < fromInteger(n) + fromInteger(n)) begin YLoc d = extend(i) - fromInteger(n); return d + d + 1; end
    else return fromInteger(n) + fromInteger(n) + 1;
endfunction

function XLoc mmu_x(UInt#(TLog#(NUM_MMU)) i); XLoc r = extend(i) % fromInteger(n); return r + r + 1; endfunction
function YLoc mmu_y(UInt#(TLog#(NUM_MMU)) i); YLoc q = extend(i) / fromInteger(n); return q + q + 1; endfunction

function XLoc pmu_gx(UInt#(TLog#(NUM_PMU)) i);
    UInt#(32) r = zeroExtend(i) % fromInteger(n);
    UInt#(32) q = zeroExtend(i) / fromInteger(n);
    if (pack(q)[0] == 0) return truncate(r + r + 2);
    else return truncate(r + r + 1);
endfunction
function YLoc pmu_gy(UInt#(TLog#(NUM_PMU)) i);
    UInt#(32) q = zeroExtend(i) / fromInteger(n);
    return truncate(q + 1);
endfunction

function XLoc cu_x(UInt#(TLog#(NUM_CU)) i);
    XLoc r = extend(i) % fromInteger(n);
`ifdef HYBRID_HIERARCHICAL
    return i==fromInteger(n*n) ? fromInteger(2*n+1) : r + r + 2;
`else
    return r + r + 2;
`endif
endfunction
function YLoc cu_y(UInt#(TLog#(NUM_CU)) i);
    YLoc q = extend(i) / fromInteger(n);
`ifdef HYBRID_HIERARCHICAL
    return i==fromInteger(n*n) ? 0 : q + q + 2;
`else
    return q + q + 2;
`endif
endfunction

// locationToLinear: map (x,y) to linear index across all types.
// Layout for NxN grid: (2N+1) columns x (2N+2) rows.
//   IO  [0,        3N-1]:            top (y=0, odd x), left (x=0, odd y), bottom (y=2N+1, odd x)
//   MMU [3N,       3N+N^2-1]:        odd x, odd y in center
//   PMU [3N+N^2,   3N+N^2+N(2N+1)-1]: even x odd y (original) + odd x even y (was MU)
//   CU  [3N+N^2+N(2N+1), ...]:       even x, even y in center
function UInt#(32) locationToLinear(XLoc x, YLoc y);
    Bit#(32) xb = extend(pack(x));
    Bit#(32) yb = extend(pack(y));
    UInt#(32) xv = unpack(xb);
    UInt#(32) yv = unpack(yb);
    UInt#(32) n   = fromInteger(valueOf(GRID_N));
    UInt#(32) n2  = n * n;
    UInt#(32) n_pmu = n * (2 * n + 1);
    UInt#(32) max_y = 2 * n + 1;
    UInt#(32) base_mmu = 3 * n;
    UInt#(32) base_pmu = base_mmu + n2;
    UInt#(32) base_cu  = base_pmu + n_pmu;
`ifdef HYBRID_HIERARCHICAL
    if (yv == 0 && xv == 2*n+1) return base_cu+n2;
    else
`endif
    if      (yv == 0)                              return (xv - 1) >> 1;
    else if (xv == 0)                              return n + ((yv - 1) >> 1);
    else if (yv == max_y && xb[0] == 1)            return 2 * n + ((xv - 1) >> 1);
    else if (yb[0] == 1 && xb[0] == 1)             return base_mmu + ((yv - 1) >> 1) * n + ((xv - 1) >> 1);
    else if (yb[0] == 1 && xb[0] == 0)             return base_pmu + (yv - 1) * n + ((xv - 2) >> 1);
    else if (yb[0] == 0 && xb[0] == 1)             return base_pmu + (yv - 1) * n + ((xv - 1) >> 1);
    else                                           return base_cu  + ((yv - 2) >> 1) * n + ((xv - 2) >> 1);
endfunction

`endif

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
        ComputeType_COMM: return 5 * max_per_type;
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
                     (loc < 4 * max_per_type) ? ComputeType_MMU :
                     (loc < 5 * max_per_type) ? ComputeType_PMU : ComputeType_COMM;
    UInt#(32) base_offset = (loc < max_per_type) ? 0 :
                            (loc < 2 * max_per_type) ? max_per_type :
                            (loc < 3 * max_per_type) ? 2 * max_per_type :
                            (loc < 4 * max_per_type) ? 3 * max_per_type :
                            (loc < 5 * max_per_type) ? 4 * max_per_type : 5 * max_per_type;
    return GlobalPortID {sid: StreamID {id: truncate(loc - base_offset), compute_type: ct}, pid: 0};
endfunction
