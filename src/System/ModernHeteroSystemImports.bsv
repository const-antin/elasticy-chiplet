import Types::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import Parameters::*;


typedef TMul#(3, GRID_N) NUM_IO;
typedef TMul#(GRID_N, GRID_N) NUM_CU;
typedef 0 NUM_MU;
typedef NUM_CU NUM_MMU;
// PMU pool = interior grid PMUs + 8 edge PMUs on the border ring (one ingress + one egress
// per side: N,S,W,E). Edge PMUs are ordinary PMUs in the same scheduler pool so a source can
// target them via the normal handshake; they are distinguished only by their program config:
//   - ingress: passthrough bufferize (absorbs the credit-less cross-chip stream, off-chip spill)
//   - egress:  all stages Invalid => pure forwarder onto the credit-less link toward the ingress
// Index layout: [0,NUM_PMU_GRID) grid; then 4 ingress (N,S,W,E); then 4 egress (N,S,W,E).
typedef TMul#(NUM_PMUS_X, NUM_PMUS_Y) NUM_PMU_GRID;
typedef 4 NUM_INGRESS_PMU;
typedef 4 NUM_EGRESS_PMU;
typedef TAdd#(NUM_INGRESS_PMU, NUM_EGRESS_PMU) NUM_EDGE_PMU;
typedef TAdd#(NUM_PMU_GRID, NUM_EDGE_PMU) NUM_PMU;
// Off-chip bandwidth (credits): tune refill + bucket caps; SMU batching via burst/tile costs.
typedef TAdd#(NUM_IO, NUM_PMU) OFFCHIP_CREDIT_CLIENTS;
typedef 2 OFFCHIP_READ_REFILL_PER_CYCLE;
typedef 1 OFFCHIP_WRITE_REFILL_PER_CYCLE;
typedef 2 OFFCHIP_READ_BUCKET_MAX;
typedef 2 OFFCHIP_WRITE_BUCKET_MAX;// Credits consumed per SMU off-chip read burst start (set to FRAMES_PER_SET or OFFCHIP_FRPS for set-style charging).
typedef 1 OFFCHIP_READ_BURST_CREDITS;
typedef 1 OFFCHIP_WRITE_OC_TILE_CREDITS;
// Per-chip fabric has a 1-tile border ring on all four sides for edge ingress/egress tiles.
// The old (2N+1)x(2N+2) interior is shifted by (+1,+1) into x in [1..2N+1], y in [1..2N+2];
// the border ring occupies x in {0, 2N+2} and y in {0, 2N+3}. Scheduler corner stays (0,0).
typedef TAdd#(TMul#(2, GRID_N), 3) HETERO_IC_WIDTH;
typedef TAdd#(TMul#(2, GRID_N), 4) HETERO_IC_HEIGHT;

// Total absolute-coordinate extent of the multi-chip grid (CHIPS_X x CHIPS_Y tiles).
typedef TMul#(CHIPS_X, HETERO_IC_WIDTH)  TOTAL_IC_WIDTH;
typedef TMul#(CHIPS_Y, HETERO_IC_HEIGHT) TOTAL_IC_HEIGHT;

typedef TAdd#(NUM_IO, TAdd#(NUM_CU, TAdd#(NUM_MMU, NUM_PMU))) NUM_RESOURCES;
typedef 4  NUM_PAGE_SIZE;
typedef 800 NUM_TOTAL_PAGES;
typedef 5 NUM_COMPUTE_TYPES; // IO, CU, MU, MMU, PMU
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_INSTRUCTIONS;  // Number of instructions that can be stored
typedef TMul#(NUM_COMPUTE_TYPES, MAX_STREAM_IDS_PER_TYPE) NUM_ENTRIES;  // Preemption table entries (should be >= 5 * MAX_STREAM_IDS_PER_TYPE)

// Grid scale and per-resource coordinates (shared by ModernHeteroSystem and SchedulerImport synthesize wrappers)
Integer n = valueOf(GRID_N);

// All interior placements are shifted by (+1,+1) relative to the pre-border layout so the
// new border ring (x in {0, 2N+2}, y in {0, 2N+3}) is free for edge ingress/egress tiles.
function XLoc io_x(UInt#(TLog#(NUM_IO)) i);
    if (i < fromInteger(n)) return extend(i) + extend(i) + 2;
    else if (i < fromInteger(n) + fromInteger(n)) return 1;
    else begin XLoc d = extend(i) - fromInteger(n) - fromInteger(n); return d + d + 2; end
endfunction
function YLoc io_y(UInt#(TLog#(NUM_IO)) i);
    if (i < fromInteger(n)) return 1;
    else if (i < fromInteger(n) + fromInteger(n)) begin YLoc d = extend(i) - fromInteger(n); return d + d + 2; end
    else return fromInteger(n) + fromInteger(n) + 2;
endfunction

function XLoc to_xloc(XLoc t) = t;
function YLoc to_yloc(YLoc t) = t;

function XLoc mmu_x(UInt#(TLog#(NUM_MMU)) i); XLoc r = extend(i) % fromInteger(n); return r + r + 2; endfunction
function YLoc mmu_y(UInt#(TLog#(NUM_MMU)) i); YLoc q = extend(i) / fromInteger(n); return q + q + 2; endfunction

// PMU coordinates. Interior grid PMUs (index < NUM_PMU_GRID) follow the shifted checkerboard.
// The next 8 indices are the edge PMUs on the border ring, two per side (ingress then egress):
//   ingress d=0 N (N+1,0)   d=1 S (N+1,2N+3)   d=2 W (0,N+1)   d=3 E (2N+2,N+1)
//   egress  d=4 N (N+2,0)   d=5 S (N+2,2N+3)   d=6 W (0,N+2)   d=7 E (2N+2,N+2)
function XLoc pmu_gx(UInt#(TLog#(NUM_PMU)) i);
    UInt#(32) ii = zeroExtend(i);
    UInt#(32) g  = fromInteger(valueOf(NUM_PMU_GRID));
    if (ii >= g) begin
        UInt#(32) d = ii - g;
        if      (d == 0) return fromInteger(n + 1);      // ingress North
        else if (d == 1) return fromInteger(n + 1);      // ingress South
        else if (d == 2) return 0;                       // ingress West
        else if (d == 3) return fromInteger(2*n + 2);    // ingress East
        else if (d == 4) return fromInteger(n + 2);      // egress North
        else if (d == 5) return fromInteger(n + 2);      // egress South
        else if (d == 6) return 0;                       // egress West
        else             return fromInteger(2*n + 2);    // egress East
    end else begin
        UInt#(32) r = ii % fromInteger(n);
        UInt#(32) q = ii / fromInteger(n);
        if (pack(q)[0] == 0) return truncate(r + r + 3);
        else return truncate(r + r + 2);
    end
endfunction
function YLoc pmu_gy(UInt#(TLog#(NUM_PMU)) i);
    UInt#(32) ii = zeroExtend(i);
    UInt#(32) g  = fromInteger(valueOf(NUM_PMU_GRID));
    if (ii >= g) begin
        UInt#(32) d = ii - g;
        if      (d == 0) return 0;                       // ingress North
        else if (d == 1) return fromInteger(2*n + 3);    // ingress South
        else if (d == 2) return fromInteger(n + 1);      // ingress West
        else if (d == 3) return fromInteger(n + 1);      // ingress East
        else if (d == 4) return 0;                       // egress North
        else if (d == 5) return fromInteger(2*n + 3);    // egress South
        else if (d == 6) return fromInteger(n + 2);      // egress West
        else             return fromInteger(n + 2);      // egress East
    end else begin
        UInt#(32) q = ii / fromInteger(n);
        return truncate(q + 2);
    end
endfunction

function XLoc cu_x(UInt#(TLog#(NUM_CU)) i); XLoc r = extend(i) % fromInteger(n); return r + r + 3; endfunction
function YLoc cu_y(UInt#(TLog#(NUM_CU)) i); YLoc q = extend(i) / fromInteger(n); return q + q + 3; endfunction

// id → coords
function Tuple2#(XLoc, YLoc) io_id_to_coords(UInt#(TLog#(NUM_IO)) i)  = tuple2(to_xloc(io_x(i)),   to_yloc(io_y(i)));
function Tuple2#(XLoc, YLoc) cu_id_to_coords(UInt#(TLog#(NUM_CU)) i)  = tuple2(to_xloc(cu_x(i)),   to_yloc(cu_y(i)));
function Tuple2#(XLoc, YLoc) mmu_id_to_coords(UInt#(TLog#(NUM_MMU)) i) = tuple2(to_xloc(mmu_x(i)),  to_yloc(mmu_y(i)));
function Tuple2#(XLoc, YLoc) pmu_id_to_coords(UInt#(TLog#(NUM_PMU)) i) = tuple2(to_xloc(pmu_gx(i)), to_yloc(pmu_gy(i)));

// coords → id (inverses of the _x/_y functions; arguments are raw local grid coordinates)
function UInt#(TLog#(NUM_IO)) io_coords_to_id(Location l);
    let x = l.x;
    let y = l.y;
    if (y == 1)      return truncate((x - 2) / 2);
    else if (x == 1) return truncate(fromInteger(n) + (y - 2) / 2);
    else             return truncate(2*fromInteger(n) + (x - 2) / 2);
endfunction
function UInt#(TLog#(NUM_CU)) cu_coords_to_id(Location l); let x = l.x; let y = l.y; return truncate(((y - 3) / 2) * fromInteger(n) + (x - 3) / 2); endfunction
function UInt#(TLog#(NUM_MMU)) mmu_coords_to_id(Location l); let x = l.x; let y = l.y; return truncate(((y - 2) / 2) * fromInteger(n) + (x - 2) / 2); endfunction
function UInt#(TLog#(NUM_PMU)) pmu_coords_to_id(Location l);
    Bit#(32) xb = extend(pack(l.x));
    Bit#(32) yb = extend(pack(l.y));
    UInt#(32) xv = unpack(xb);
    UInt#(32) yv = unpack(yb);
    UInt#(32) g  = fromInteger(valueOf(NUM_PMU_GRID));
    // Border ring => edge PMU. Each side holds an ingress (inner coord = N+1) and an egress
    // (inner coord = N+2). Interior grid PMUs never sit on the ring, so these are unambiguous.
    if (yv == 0)                                                    // North border
        return (xv == fromInteger(n + 1)) ? truncate(g + 0) : truncate(g + 4);
    else if (yv == fromInteger(2*n + 3))                           // South border
        return (xv == fromInteger(n + 1)) ? truncate(g + 1) : truncate(g + 5);
    else if (xv == 0)                                               // West border
        return (yv == fromInteger(n + 1)) ? truncate(g + 2) : truncate(g + 6);
    else if (xv == fromInteger(2*n + 2))                           // East border
        return (yv == fromInteger(n + 1)) ? truncate(g + 3) : truncate(g + 7);
    else begin
        UInt#(32) q = yv - 2;
        UInt#(32) r;
        if (pack(q)[0] == 0) r = (xv - 3) / 2;
        else r = (xv - 2) / 2;
        return truncate(q * fromInteger(n) + r);
    end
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
    if      (yv == 0)                              return (xv - 1) >> 1;
    else if (xv == 0)                              return n + ((yv - 1) >> 1);
    else if (yv == max_y && xb[0] == 1)            return 2 * n + ((xv - 1) >> 1);
    else if (yb[0] == 1 && xb[0] == 1)             return base_mmu + ((yv - 1) >> 1) * n + ((xv - 1) >> 1);
    else if (yb[0] == 1 && xb[0] == 0)             return base_pmu + (yv - 1) * n + ((xv - 2) >> 1);
    else if (yb[0] == 0 && xb[0] == 1)             return base_pmu + (yv - 1) * n + ((xv - 1) >> 1);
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