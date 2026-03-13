package PMUTypes;

import Parameters::*;
import Vector::*;

// ============================================================================
// PMU-specific field-width types, derived from compile-time parameters
// ============================================================================

typedef TMax#(1, TLog#(TMax#(NUM_PMUS_X, NUM_PMUS_Y))) PMU_COORD_SZ;
typedef TMax#(1, TLog#(TMax#(SETS, OFFCHIP_SETS)))     PMU_SET_SZ;
typedef TMax#(1, TLog#(TMax#(FRAMES_PER_SET, OFFCHIP_FRPS))) PMU_IDX_SZ;

typedef UInt#(PMU_COORD_SZ) PMUCoord;
typedef UInt#(PMU_SET_SZ)   PMUSetId;
typedef UInt#(PMU_IDX_SZ)   PMUFrameId;

// ============================================================================
// PMUStorageLoc -- unified address for on-chip and off-chip storage
// ============================================================================

typedef enum { LOC_ONCHIP, LOC_OFFCHIP } LocKind deriving (Bits, Eq, FShow);

typedef struct {
    LocKind    kind;
    PMUCoord   x;
    PMUCoord   y;
    PMUSetId   set;
    PMUFrameId idx;
} PMUStorageLoc deriving (Bits, Eq, FShow);

function PMUStorageLoc makeLoc(LocKind kind, PMUCoord x, PMUCoord y,
                               PMUSetId set, PMUFrameId idx);
    return PMUStorageLoc { kind: kind, x: x, y: y, set: set, idx: idx };
endfunction

function Bool locIsLocal(PMUStorageLoc loc, PMUCoord px, PMUCoord py);
    return loc.x == px && loc.y == py;
endfunction

function Bool locEq(PMUStorageLoc a, PMUStorageLoc b);
    return a.kind == b.kind && a.x == b.x && a.y == b.y
        && a.set == b.set && a.idx == b.idx;
endfunction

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

function PMUDir oppositeDir(PMUDir d);
    case (d)
        DIR_N: return DIR_S;
        DIR_S: return DIR_N;
        DIR_W: return DIR_E;
        DIR_E: return DIR_W;
    endcase
endfunction

function Maybe#(PMUDir) routingDirection(PMUCoord fx, PMUCoord fy,
                                          PMUCoord tx, PMUCoord ty);
    if (ty > fy)      return tagged Valid DIR_N;
    else if (ty < fy) return tagged Valid DIR_S;
    else if (tx > fx) return tagged Valid DIR_E;
    else if (tx < fx) return tagged Valid DIR_W;
    else              return tagged Invalid;
endfunction

// ============================================================================
// TaggedTile -- tile with stop token (mirrors C TaggedTile)
// ============================================================================

typedef struct {
    Tile      t;
    StopToken st;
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
// TokenOut -- pending token output
// ============================================================================

typedef struct {
    PMUStorageLoc head;
    StopToken       st;
} TokenOut deriving (Bits, Eq, FShow);

// ============================================================================
// LoadBufEntry -- entry in the load buffer
// ============================================================================

typedef struct {
    PMUTaggedTile           data;
    PMUStorageLoc         loc;
    Maybe#(PMUStorageLoc) next;
    UInt#(32)               epoch;
    Bool                    dealloc;
} LoadBufEntry deriving (Bits, Eq, FShow);

// ============================================================================
// LinkUpd -- staged metadata write (applied during commit)
// ============================================================================

typedef struct {
    PMUStorageLoc prev;
    PMUStorageLoc next_loc;
    NextKind        kind;
} LinkUpd deriving (Bits, Eq, FShow);

// ============================================================================
// Inter-PMU message inner types
// ============================================================================

typedef struct {
    PMUCoord origin_x;
    PMUCoord origin_y;
    PMUCoord target_x;
    PMUCoord target_y;
} MsgHeader deriving (Bits, Eq, FShow);

typedef struct {
    PMUTaggedTile           data;
    PMUStorageLoc         loc;
    Maybe#(PMUStorageLoc) next;
    UInt#(32)               epoch;
} MsgStoreLoad deriving (Bits, Eq, FShow);

typedef struct {
    PMUStorageLoc loc;
    Bool            dealloc;
    StopToken       st;
    UInt#(32)       epoch;
} MsgReqLoad deriving (Bits, Eq, FShow);

typedef struct {
    PMUStorageLoc loc;
    UInt#(8)        current_depth;
} MsgSpace deriving (Bits, Eq, FShow);

typedef struct {
    PMUStorageLoc loc;
} MsgDealloc deriving (Bits, Eq, FShow);

typedef struct {
    PMUStorageLoc prev;
    PMUStorageLoc next_loc;
} MsgUpdNext deriving (Bits, Eq, FShow);

// ============================================================================
// Per-channel message types -- each channel carries only the payload it needs,
// avoiding the bloat of a single tagged union sized to the largest variant.
// ============================================================================

// Space request (neighbor → neighbor)
typedef struct {
    MsgHeader hdr;
    MsgSpace  body;
} PMUReqSpaceMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUReqSpaceMsg)) PMUReqSpaceBits;

// Space response (neighbor → neighbor): Valid loc = yes, Invalid = no
typedef struct {
    MsgHeader          hdr;
    Maybe#(MsgSpace)   body;
} PMURspSpaceMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMURspSpaceMsg)) PMURspSpaceBits;

// Dealloc (neighbor → neighbor)
typedef struct {
    MsgHeader  hdr;
    MsgDealloc body;
} PMUDeallocMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUDeallocMsg)) PMUDeallocBits;

// Link update (neighbor → neighbor)
typedef struct {
    MsgHeader  hdr;
    MsgUpdNext body;
} PMUUpdMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUUpdMsg)) PMUUpdBits;

// Request load data (neighbor → neighbor)
typedef struct {
    MsgHeader  hdr;
    MsgReqLoad body;
} PMUReqDataMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUReqDataMsg)) PMUReqDataBits;

// NoC store/load (the large payload channel)
typedef struct {
    MsgHeader    hdr;
    Bool         is_load;
    MsgStoreLoad body;
} PMUNocMsg deriving (Bits, Eq, FShow);
typedef Bit#(SizeOf#(PMUNocMsg)) PMUNocBits;

// ============================================================================
// Packed bits types for FIFOs (compile speed)
// ============================================================================

typedef Bit#(SizeOf#(LoadBufEntry)) LoadBufEntryBits;
typedef Bit#(SizeOf#(LinkUpd)) LinkUpdBits;

// ============================================================================
// Message constructors
// ============================================================================

function MsgHeader mkHdr(PMUCoord ox, PMUCoord oy, PMUCoord tx, PMUCoord ty);
    return MsgHeader { origin_x: ox, origin_y: oy,
                       target_x: tx, target_y: ty };
endfunction

function PMUNocMsg msgStore(PMUCoord ox, PMUCoord oy,
                            PMUStorageLoc loc, PMUTaggedTile data,
                            Maybe#(PMUStorageLoc) next,
                            PMUCoord tx, PMUCoord ty);
    return PMUNocMsg {
        hdr: mkHdr(ox, oy, tx, ty), is_load: False,
        body: MsgStoreLoad { data: data, loc: loc, next: next, epoch: 0 }
    };
endfunction

function PMUNocMsg msgLoad(PMUCoord ox, PMUCoord oy,
                           PMUStorageLoc loc, PMUTaggedTile data,
                           Maybe#(PMUStorageLoc) next,
                           PMUCoord tx, PMUCoord ty, UInt#(32) epoch);
    return PMUNocMsg {
        hdr: mkHdr(ox, oy, tx, ty), is_load: True,
        body: MsgStoreLoad { data: data, loc: loc, next: next, epoch: epoch }
    };
endfunction

function PMUReqSpaceMsg msgReqSpace(PMUCoord ox, PMUCoord oy);
    return PMUReqSpaceMsg {
        hdr: mkHdr(ox, oy, 0, 0),
        body: MsgSpace { loc: makeLoc(LOC_ONCHIP, 0, 0, 0, 0), current_depth: 1 }
    };
endfunction

function PMURspSpaceMsg msgRspYes(PMUCoord ox, PMUCoord oy, PMUStorageLoc loc);
    return PMURspSpaceMsg {
        hdr: mkHdr(ox, oy, 0, 0),
        body: tagged Valid MsgSpace { loc: loc, current_depth: 0 }
    };
endfunction

function PMURspSpaceMsg msgRspNo(PMUCoord ox, PMUCoord oy);
    return PMURspSpaceMsg {
        hdr: mkHdr(ox, oy, 0, 0),
        body: tagged Invalid
    };
endfunction

function PMUDeallocMsg msgDealloc(PMUCoord ox, PMUCoord oy,
                                  PMUStorageLoc loc,
                                  PMUCoord tx, PMUCoord ty);
    return PMUDeallocMsg {
        hdr: mkHdr(ox, oy, tx, ty),
        body: MsgDealloc { loc: loc }
    };
endfunction

function PMUUpdMsg msgUpdNext(PMUCoord ox, PMUCoord oy,
                              PMUStorageLoc prev, PMUStorageLoc next_loc,
                              PMUCoord tx, PMUCoord ty);
    return PMUUpdMsg {
        hdr: mkHdr(ox, oy, tx, ty),
        body: MsgUpdNext { prev: prev, next_loc: next_loc }
    };
endfunction

function PMUReqDataMsg msgReqLoad(PMUCoord ox, PMUCoord oy,
                                  PMUStorageLoc loc, Bool dealloc,
                                  StopToken st, UInt#(32) epoch,
                                  PMUCoord tx, PMUCoord ty);
    return PMUReqDataMsg {
        hdr: mkHdr(ox, oy, tx, ty),
        body: MsgReqLoad { loc: loc, dealloc: dealloc, st: st, epoch: epoch }
    };
endfunction

// ============================================================================
// PMUSavedState -- preemption state for reconfigure/restore
// ============================================================================

typedef struct {
    Maybe#(PMUStorageLoc) last_written;
    Maybe#(PMUStorageLoc) next_to_dequeue;
    Maybe#(PMUStorageLoc) head;
    Maybe#(PMUStorageLoc) next_free;
    UInt#(32)               rank;
    StopToken               input_token_st;
    Bool                    input_token_dealloc;
    UInt#(32)               epoch;
    Maybe#(TokenOut)        pending_token_out;
} PMUSavedState deriving (Bits, Eq, FShow);

endpackage
