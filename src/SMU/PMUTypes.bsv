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

function VPReference makeVPRef(PMUCoord x, PMUCoord y, VirtualPointer vp);
    return VPReference { x: x, y: y, vp: vp };
endfunction

function VPStorageLoc makeVPLoc(PMUCoord x, PMUCoord y, VirtualPointer vp, PMUFrameId idx);
    return VPStorageLoc { x: x, y: y, vp: vp, idx: idx };
endfunction

function Bool vpLocIsLocal(VPStorageLoc loc, PMUCoord px, PMUCoord py);
    return loc.x == px && loc.y == py;
endfunction

function Bool vpRefIsLocal(VPReference vr, PMUCoord px, PMUCoord py);
    return vr.x == px && vr.y == py;
endfunction

function VPReference vpLocToRef(VPStorageLoc loc);
    return VPReference { x: loc.x, y: loc.y, vp: loc.vp };
endfunction

function VPStorageLoc vpRefToLoc(VPReference vr, PMUFrameId idx);
    return VPStorageLoc { x: vr.x, y: vr.y, vp: vr.vp, idx: idx };
endfunction

// ============================================================================
// PMUStorageLoc -- physical address (retained for internal physical addressing)
// ============================================================================

typedef struct {
    LocKind    kind;
    PMUCoord   x;
    PMUCoord   y;
    PMUSetId   set;
    PMUFrameId idx;
} PMUStorageLoc deriving (Bits, Eq, FShow);

typedef struct {
    PMUCoord       x;
    PMUCoord       y;
    VirtualPointer vp;
    PMUFrameId     idx;
    Bool           dealloc;
    StopToken      st;
} PMUReadReq deriving (Bits, Eq, FShow);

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
    EndToken    et;
} TokenOut deriving (Bits, Eq, FShow);

// ============================================================================
// LoadBufEntry -- entry in the load buffer (VP-based)
// ============================================================================

typedef struct {
    PMUTaggedTile        data;
    VPStorageLoc         loc;
    Maybe#(VPStorageLoc) next;
    UInt#(32)            epoch;
    Bool                 dealloc;
} LoadBufEntry deriving (Bits, Eq, FShow);

// ============================================================================
// LinkUpd -- staged metadata write (VP-based)
// ============================================================================

typedef struct {
    VPStorageLoc prev;
    VPReference  next_ref;
    NextKind     kind;
} LinkUpd deriving (Bits, Eq, FShow);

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
    UInt#(32)            epoch;
    Bool                 eos;
    StopToken            store_rank;
} MsgStoreLoad deriving (Bits, Eq, FShow);

typedef struct {
    VPStorageLoc loc;
    UInt#(32)    epoch;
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
                            VPStorageLoc loc, PMUTaggedTile data,
                            Maybe#(VPStorageLoc) next,
                            PMUCoord tx, PMUCoord ty, Bool eos,
                            StopToken rank);
    return PMUNocMsg {
        hdr: mkHdr(ox, oy, tx, ty), is_load: False,
        body: MsgStoreLoad { data: data, loc: loc, next: next, epoch: 0, eos: eos, store_rank: rank }
    };
endfunction

function PMUNocMsg msgLoad(PMUCoord ox, PMUCoord oy,
                           VPStorageLoc loc, PMUTaggedTile data,
                           Maybe#(VPStorageLoc) next,
                           PMUCoord tx, PMUCoord ty, UInt#(32) epoch);
    return PMUNocMsg {
        hdr: mkHdr(ox, oy, tx, ty), is_load: True,
        body: MsgStoreLoad { data: data, loc: loc, next: next, epoch: epoch, eos: False, store_rank: 0 }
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
                                  VPStorageLoc loc, UInt#(32) epoch,
                                  PMUCoord tx, PMUCoord ty);
    return PMUReqDataMsg {
        hdr: mkHdr(ox, oy, tx, ty),
        body: MsgReqLoad { loc: loc, epoch: epoch }
    };
endfunction

// ============================================================================
// PMUSavedState -- preemption state for reconfigure/restore (VP-based)
// ============================================================================

typedef struct {
    Maybe#(VPStorageLoc) last_written;
    Maybe#(PMUReadReq)   next_to_dequeue;
    Maybe#(VPReference)  head;
    Maybe#(TokenOut)     pending_token_out;
} PMUSavedState deriving (Bits, Eq, FShow);

endpackage
