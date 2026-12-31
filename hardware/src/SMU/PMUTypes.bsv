`include "ChipletIO.bsvh"
package PMUTypes;

import Parameters::*;
import Vector::*;
`ifdef NODE_LAYOUT
import NodeLayout::*;
`endif

// ============================================================================
// PMU-specific field-width types, derived from compile-time parameters
// ============================================================================

// At least 3 bits so RetileTranspose 2D batch descriptors can pack
// base_vaddr[2:0] in x and n_tok[7:5] (e.g. n_tok=128) in y even on
// small/OOC grids where CHIP_NEIGHBOR_WIDTH <= 4.
typedef TMax#(3, TLog#(TMax#(CHIP_NEIGHBOR_WIDTH, CHIP_NEIGHBOR_HEIGHT))) PMU_COORD_SZ;
typedef TMax#(1, TLog#(TMax#(SETS, OFFCHIP_SETS)))     PMU_SET_SZ;
typedef TMax#(1, TLog#(TMax#(FRAMES_PER_SET, OFFCHIP_FRPS))) PMU_IDX_SZ;

typedef UInt#(PMU_COORD_SZ) PMUCoord;
typedef UInt#(PMU_SET_SZ)   PMUSetId;
typedef UInt#(PMU_IDX_SZ)   PMUFrameId;

// ============================================================================
// LocKind -- on-chip vs off-chip discriminator
// ============================================================================

typedef enum { LOC_ONCHIP, LOC_OFFCHIP } LocKind deriving (Bits, Eq, FShow);

// ============================================================================
// Virtual Pointer types
// ============================================================================

typedef TAdd#(SETS, OFFCHIP_SETS) TOTAL_VP_SPACE;
typedef TMax#(1, TLog#(TOTAL_VP_SPACE)) VP_SZ;
typedef UInt#(VP_SZ) VirtualPointer;

typedef 8 NUM_EVICT_RANKS;
typedef UInt#(TMax#(1, TLog#(NUM_EVICT_RANKS))) EvictRank;

typedef struct {
    LocKind  kind;
    PMUSetId set;
} VPMapping deriving (Bits, Eq, FShow);

typedef struct {
    PMUCoord       x;
    PMUCoord       y;
    VirtualPointer vp;
} VPReference deriving (Bits, Eq, FShow);

typedef struct {
    PMUCoord       x;
    PMUCoord       y;
    VirtualPointer vp;
    PMUFrameId     idx;
} VPStorageLoc deriving (Bits, Eq, FShow);

typedef struct {
    VirtualPointer   vp;
    StopToken        rank;
    Maybe#(PMUSetId) next_set;
    Maybe#(PMUSetId) prev_set;
} EvictListEntry deriving (Bits, Eq, FShow);

typedef struct {
    PMUSetId                 target;
    Maybe#(Maybe#(PMUSetId)) new_prev_set;
    Maybe#(Maybe#(PMUSetId)) new_next_set;
} EcPatch deriving (Bits, Eq, FShow);

typedef Bit#(SizeOf#(EcPatch)) EcPatchBits;

function VPReference makeVPRef(PMUCoord x, PMUCoord y, VirtualPointer vp);
    return VPReference { x: x, y: y, vp: vp };
endfunction

function VPStorageLoc makeVPLoc(PMUCoord x, PMUCoord y, VirtualPointer vp, PMUFrameId idx);
    return VPStorageLoc { x: x, y: y, vp: vp, idx: idx };
endfunction

function Bool vpLocIsLocal(VPStorageLoc loc, PMUCoord px, PMUCoord py);
    return loc.x == px && loc.y == py;
endfunction

function VPReference vpLocToRef(VPStorageLoc loc);
    return VPReference { x: loc.x, y: loc.y, vp: loc.vp };
endfunction

// A page is identified by its OWNER plus its VP number, never by the VP number
// alone: VP spaces are per-PMU, so a page spilled to a neighbor can carry the
// same number as a local one, and a recycled VP can be reissued to a different
// page. Comparing numbers alone makes two distinct pages look identical.
function Bool vpLocSamePage(VPStorageLoc a, VPStorageLoc b);
    return a.x == b.x && a.y == b.y && a.vp == b.vp;
endfunction

function VPStorageLoc vpRefToLoc(VPReference vr, PMUFrameId idx);
    return VPStorageLoc { x: vr.x, y: vr.y, vp: vr.vp, idx: idx };
endfunction

typedef struct {
    PMUCoord       x;
    PMUCoord       y;
    VirtualPointer vp;
    PMUFrameId     idx;
    Bool           dealloc;
    StopToken      st;
} PMUReadReq deriving (Bits, Eq, FShow);

// ============================================================================
// NextKind -- chain metadata per frame
// ============================================================================

typedef enum {
    NEXT_PENDING,
    NEXT_NONE,
    NEXT_FRAME,
    NEXT_SET
} NextKind deriving (Bits, Eq, FShow);

// ============================================================================
// Direction
// ============================================================================

typedef enum { DIR_N, DIR_S, DIR_W, DIR_E } PMUDir deriving (Bits, Eq, FShow);

typedef 4 NUM_DIRS;

(* noinline *)
function Maybe#(PMUDir) routingDirection(PMUCoord fx, PMUCoord fy,
                                          PMUCoord tx, PMUCoord ty);
    // Control packets travel through memory endpoints, not the data routers
    // occupying holes. Each MMU cell is  A B P0 / C P1 .  and the bottom row
    // is  . P2 . , so only MMU rows cross cells, column 3c+1 runs through
    // every row, and column 3c through every row but the bottom one.
    // Coordinates are chip-wide: a DAM node's layout checks at generation
    // that the chip matches this map (designs/emit_bsv.py).
    Maybe#(PMUDir) result = tagged Invalid;
    if (ty > fy)      result = tagged Valid DIR_N;
    else if (ty < fy) result = tagged Valid DIR_S;
    else if (tx > fx) result = tagged Valid DIR_E;
    else if (tx < fx) result = tagged Valid DIR_W;
    UInt#(32) source_x = zeroExtend(fx);
    UInt#(32) source_y = zeroExtend(fy);
    UInt#(32) target_x = zeroExtend(tx);
    UInt#(32) target_y = zeroExtend(ty);
`ifdef NODE_LAYOUT
    UInt#(32) rows = fromInteger(valueOf(LAYOUT_CHIP_NEIGHBOR_ROWS));
`else
    UInt#(32) rows = fromInteger(2 * valueOf(GRID_N));
`endif
    function Bool occupied(UInt#(32) x, UInt#(32) y) =
        (y % 2 == 0 && y < rows) || (y % 2 == 1 && x % 3 != 2) || (y == rows && x % 3 == 1);
`ifdef CHIPLET_IO_PMU
`define PMU_IO_HOLE_ROUTING
`endif
`ifdef NODE_LAYOUT
`define PMU_IO_HOLE_ROUTING
`endif
`ifdef PMU_IO_HOLE_ROUTING
    Bool source_io = !occupied(source_x, source_y);
    Bool target_io = !occupied(target_x, target_y);
    UInt#(32) io_target_x = target_x;
    if (target_io) begin
        target_x = target_x % 3 == 0 ? target_x + 1 : target_x - 1;
        if (target_y > source_y) result = tagged Valid DIR_N;
        else if (target_y < source_y) result = tagged Valid DIR_S;
        else if (target_x > source_x) result = tagged Valid DIR_E;
        else if (target_x < source_x) result = tagged Valid DIR_W;
    end
    if (source_io) begin
        result = tagged Valid (source_x % 3 == 0 ? DIR_E : DIR_W);
    end
    else begin
`endif
    if (occupied(source_x, source_y) && occupied(target_x, target_y)) begin
        UInt#(32) column = source_x % 3;
        if (source_x / 3 != target_x / 3) begin
            if (source_y % 2 == 0 && source_y < rows)
                result = tagged Valid (target_x > source_x ? DIR_E : DIR_W);
            // Leave a CU or bottom row for the nearest MMU row toward the
            // destination; the bottom row can only go upward.
            else if (target_y > source_y && source_y + 1 < rows)
                result = tagged Valid DIR_N;
            else result = tagged Valid DIR_S;
        end
        // Within a cell, change rows on a column that reaches the target row.
        else if (source_y != target_y && !(column == 1 || (column == 0 && target_y < rows)))
            result = tagged Valid (column == 0 ? DIR_E : DIR_W);
    end
`ifdef PMU_IO_HOLE_ROUTING
        if (target_io && source_x == target_x && source_y == target_y)
            result = tagged Valid (io_target_x > source_x ? DIR_E : DIR_W);
    end
    if (fx == tx && fy == ty) result = tagged Invalid;
`endif
    // Also preserves legacy isolated-PMU test coordinates outside this mesh.
    return result;
endfunction

// ============================================================================
// TaggedTile -- tile with stop token (mirrors C TaggedTile)
// ============================================================================

typedef struct {
    Tile      t;
    StopToken st;
    TileSt    t_st;
    EndToken  et;
} PMUTaggedTile deriving (Bits, Eq, FShow);

// ============================================================================
// StopEval -- result of processStopToken
// ============================================================================

typedef struct {
    StopToken new_st;
    Bool      emit;
} StopEval deriving (Bits, Eq, FShow);

function StopEval processStopToken(StopToken st, StopToken rank);
    if (st >= rank)
        return StopEval { new_st: st - rank, emit: True };
    else
        return StopEval { new_st: st, emit: False };
endfunction

// ============================================================================
// TokenOut -- pending token output (VP-based)
// ============================================================================

typedef struct {
    VPReference head;
    StopToken   st;
    TileSt      t_st;
    EndToken    et;
} TokenOut deriving (Bits, Eq, FShow);

// ============================================================================
// LoadBufEntry -- entry in the load buffer (VP-based)
// ============================================================================

typedef struct {
    PMUTaggedTile        data;
    VPStorageLoc         loc;
    Maybe#(VPStorageLoc) next;
    Bool                 dealloc;
    // The issue stage already queued this entry's successor. Retirement must
    // not infer that from a global cursor, which may be several pages ahead.
    Bool                 next_issued;
    // True when this entry was produced by a parallel (reblock) read. For such
    // entries the et stamped in `data` is authoritative (set only on the true
    // final tile of the stream), so the output end token is emitted directly
    // from data.et rather than being gated behind dealloc (which, in parallel
    // mode, lands on the sub-block head rather than the last tile).
    Bool                 par_read;
    // Passthrough tail preview: the frame was the write tail when read, so
    // its successor link was not yet known. The payload is emitted, but the
    // frame is not retired; the reader reads it again once the link settles.
    Bool                 pt_preview;
    // That second read of a previewed frame. It retires the frame (dealloc,
    // continuation, final-beat End) but is not presented: its payload has
    // already been emitted by the preview.
    Bool                 pt_resolve;
} LoadBufEntry deriving (Bits, Eq, FShow);

// ============================================================================
// LinkUpd -- staged metadata write (VP-based)
// ============================================================================

typedef struct {
    VPStorageLoc prev;
    VPReference  next_ref;
    NextKind     kind;
} LinkUpd deriving (Bits, Eq, FShow);

typedef struct {
    VirtualPointer prev_vp;
    PMUFrameId     prev_idx;
    VPReference    next_ref;
    NextKind       kind;
} LinkUpdLocal deriving (Bits, Eq, FShow);

// ============================================================================
// Inter-PMU message inner types (VP-based)
// ============================================================================

typedef struct {
    PMUCoord origin_x;
    PMUCoord origin_y;
    PMUCoord target_x;
    PMUCoord target_y;
} MsgHeader deriving (Bits, Eq, FShow);

typedef struct {
    PMUTaggedTile        data;
    VPStorageLoc         loc;
    Maybe#(VPStorageLoc) next;
    Bool                 eos;
    StopToken            store_rank;
} MsgStoreLoad deriving (Bits, Eq, FShow);

typedef struct {
    VPStorageLoc loc;
    UInt#(8) frame_limit; // 0 streams the whole page; otherwise cap the burst.
    Bool discard_successor; // Final release-on-End burst needs payload only.
} MsgReqLoad deriving (Bits, Eq, FShow);

typedef struct {
    VPReference loc;
    UInt#(8)    current_depth;
} MsgSpace deriving (Bits, Eq, FShow);

typedef struct {
    VPReference loc;
} MsgDealloc deriving (Bits, Eq, FShow);

typedef struct {
    VPStorageLoc prev;
    VPReference  next_ref;
} MsgUpdNext deriving (Bits, Eq, FShow);

// ============================================================================
// Per-channel message types
// ============================================================================

typedef struct {
    MsgHeader hdr;
    MsgSpace  body;
} PMUReqSpaceMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUReqSpaceMsg)) PMUReqSpaceBits;

typedef struct {
    MsgHeader          hdr;
    Maybe#(MsgSpace)   body;
} PMURspSpaceMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMURspSpaceMsg)) PMURspSpaceBits;

typedef struct {
    MsgHeader  hdr;
    MsgDealloc body;
} PMUDeallocMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUDeallocMsg)) PMUDeallocBits;

typedef struct {
    MsgHeader  hdr;
    MsgUpdNext body;
} PMUUpdMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUUpdMsg)) PMUUpdBits;

typedef struct {
    MsgHeader  hdr;
    MsgReqLoad body;
} PMUReqDataMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUReqDataMsg)) PMUReqDataBits;

typedef enum { NocData, NocAccumUpdate, NocAccumDrain, NocAccumForce, NocAccumRetileDrain, NocAccumRetileForce, NocAccumAck, NocClose }
    PMUNocOperation deriving (Bits, Eq, FShow);

// The issuer bounds outstanding updates and forbids duplicate live addresses.
// A completion carries no tile payload; owner capacity covers every issuer slot.
typedef struct {
    PMUCoord target_x;
    PMUCoord target_y;
    VPStorageLoc loc;
    Maybe#(VPStorageLoc) next;
    StopToken st;
    TileSt t_st;
    EndToken et;
} PMUAccumCompletion deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUAccumCompletion)) PMUAccumCompletionBits;

typedef struct {
    MsgHeader    hdr;
    PMUNocOperation operation;
    Bool needs_successor;
    Bool         is_load;
    MsgStoreLoad body;
} PMUNocMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUNocMsg)) PMUNocBits;

// ============================================================================
// Packed bits types for FIFOs (compile speed)
// ============================================================================

typedef Bit#(SizeOf#(LoadBufEntry)) LoadBufEntryBits;
typedef Bit#(SizeOf#(LinkUpdLocal)) LinkUpdBits;

// ============================================================================
// Message constructors
// ============================================================================

function MsgHeader mkHdr(PMUCoord ox, PMUCoord oy, PMUCoord tx, PMUCoord ty);
    return MsgHeader { origin_x: ox, origin_y: oy,
                       target_x: tx, target_y: ty };
endfunction

function PMUNocMsg msgStore(PMUCoord ox, PMUCoord oy,
                            VPStorageLoc loc, PMUTaggedTile data,
                            Maybe#(VPStorageLoc) next,
                            PMUCoord tx, PMUCoord ty, Bool eos,
                            StopToken rank);
    return PMUNocMsg {
        hdr: mkHdr(ox, oy, tx, ty), operation: NocData, needs_successor: False, is_load: False,
        body: MsgStoreLoad { data: data, loc: loc, next: next, eos: eos, store_rank: rank }
    };
endfunction

function PMUNocMsg msgLoad(PMUCoord ox, PMUCoord oy,
                           VPStorageLoc loc, PMUTaggedTile data,
                           Maybe#(VPStorageLoc) next,
                           PMUCoord tx, PMUCoord ty);
    return PMUNocMsg {
        hdr: mkHdr(ox, oy, tx, ty), operation: NocData, needs_successor: False, is_load: True,
        body: MsgStoreLoad { data: data, loc: loc, next: next, eos: False, store_rank: 0 }
    };
endfunction

function PMUReqSpaceMsg msgReqSpace(PMUCoord ox, PMUCoord oy);
    return PMUReqSpaceMsg {
        hdr: mkHdr(ox, oy, 0, 0),
        body: MsgSpace { loc: VPReference { x: 0, y: 0, vp: 0 }, current_depth: 1 }
    };
endfunction

function PMURspSpaceMsg msgRspYes(PMUCoord ox, PMUCoord oy, VPReference vr);
    return PMURspSpaceMsg {
        hdr: mkHdr(ox, oy, 0, 0),
        body: tagged Valid MsgSpace { loc: vr, current_depth: 0 }
    };
endfunction

function PMURspSpaceMsg msgRspNo(PMUCoord ox, PMUCoord oy);
    return PMURspSpaceMsg {
        hdr: mkHdr(ox, oy, 0, 0),
        body: tagged Invalid
    };
endfunction

function PMUDeallocMsg msgDealloc(PMUCoord ox, PMUCoord oy,
                                  VPReference vr,
                                  PMUCoord tx, PMUCoord ty);
    return PMUDeallocMsg {
        hdr: mkHdr(ox, oy, tx, ty),
        body: MsgDealloc { loc: vr }
    };
endfunction

function PMUUpdMsg msgUpdNext(PMUCoord ox, PMUCoord oy,
                              VPStorageLoc prev, VPReference next_ref,
                              PMUCoord tx, PMUCoord ty);
    return PMUUpdMsg {
        hdr: mkHdr(ox, oy, tx, ty),
        body: MsgUpdNext { prev: prev, next_ref: next_ref }
    };
endfunction

function PMUReqDataMsg msgReqLoad(PMUCoord ox, PMUCoord oy,
                                  VPStorageLoc loc,
                                  PMUCoord tx, PMUCoord ty);
    return PMUReqDataMsg {
        hdr: mkHdr(ox, oy, tx, ty),
        body: MsgReqLoad { loc: loc, frame_limit: 0, discard_successor: False }
    };
endfunction


// ============================================================================
// Stats fragment definitions (FPGA packetized stats export)
// ============================================================================

typedef 24 NUM_PMU_STATS_COUNTERS;
typedef TMul#(NUM_PMU_STATS_COUNTERS, 2) NUM_PMU_STATS_FRAGMENTS;

typedef 0  STAT_IDX_TILES_STORED_ONCHIP;
typedef 1  STAT_IDX_TILES_SENT_NEIGHBOR;
typedef 2  STAT_IDX_TILES_RECV_NEIGHBOR;
typedef 3  STAT_IDX_TILES_LOADED;
typedef 4  STAT_IDX_LINES_WRITTEN;
typedef 5  STAT_IDX_LOCAL_LINES_WRITTEN;
typedef 6  STAT_IDX_LINES_READ;
typedef 7  STAT_IDX_LOCAL_LINES_READ;
typedef 8  STAT_IDX_OFFCHIP_LINES_WRITTEN;
typedef 9  STAT_IDX_OFFCHIP_LINES_READ;
typedef 10 STAT_IDX_OFFCHIP_TILES_WRITTEN;
typedef 11 STAT_IDX_OFFCHIP_TILES_READ;
typedef 12 STAT_IDX_NEIGHBOR_LINES_WRITTEN;
typedef 13 STAT_IDX_NEIGHBOR_LINES_READ;
typedef 14 STAT_IDX_SETS_ALLOCATED;
typedef 15 STAT_IDX_SETS_FREED;
typedef 16 STAT_IDX_OC_SETS_ALLOCATED;
typedef 17 STAT_IDX_OC_SETS_FREED;
typedef 18 STAT_IDX_OC_SETS_FREED_REPOLL;
typedef 19 STAT_IDX_EVICTIONS;
typedef 20 STAT_IDX_EVICTED_TILES_WRITTEN;
typedef 21 STAT_IDX_TOKENS_IN;
typedef 22 STAT_IDX_TOKENS_OUT;
typedef 23 STAT_IDX_DATA_OUT;

endpackage
