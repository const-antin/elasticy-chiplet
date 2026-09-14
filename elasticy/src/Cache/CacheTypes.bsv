package CacheTypes;

import Vector::*;
import GetPut::*;
import ClientServer::*;
import Parameters::*;
import Types::*;
import PMUTypes::*;

// ================================================================
// Cache tile: the unit of storage (one tile + associated metadata)
//
// Aliased to PMUTaggedTile rather than declared separately so tile
// payloads move between the PMU and cache backends without conversion,
// and so a change to the tile metadata set can only be made in one place.
// ================================================================

typedef PMUTaggedTile CacheTile;

function CacheTile defaultCacheTile();
    return CacheTile { t: 0, st: 0, t_st: 0 };
endfunction

// ================================================================
// Virtual addressing: (StreamID, Tile_Idx) combined
// ================================================================

typedef 24 CACHE_TILE_IDX_W;
typedef UInt#(CACHE_TILE_IDX_W) TileIdx;

typedef struct {
    StreamID stream;
    TileIdx  tile_idx;
} VirtualAddr deriving (Bits, Eq, FShow);

typedef SizeOf#(VirtualAddr) VAddrWidth;

// ================================================================
// Address decomposition is done inside each cache module where
// lineSize / numSets are known type parameters.
//
// Layout (LSB to MSB of pack(VirtualAddr)):
//   [ offset  |  set_index  |  tag ]
//   offset    = TLog#(lineSize) bits
//   set_index = TLog#(numSets) bits
//   tag       = remaining bits
// ================================================================

// ================================================================
// Chunk descriptor carried by a bufferize Ref
//
// This is the cache backend's private interpretation of Ref_Inner. It is
// deliberately NOT exposed as the global `Ref` type: outside the memory
// backend, Ref stays the opaque Tuple2#(Ref_Inner, Bool) that
// ExpandRef/RepeatStatic/RepeatRef merely carry through while flipping the
// dealloc bit. Redefining `Ref` globally is what previously made the cache
// and PMU backends mutually exclusive.
// ================================================================

typedef 16 CACHE_NUM_TILES_W;
typedef UInt#(CACHE_NUM_TILES_W) CacheTileCount;

typedef struct {
    StreamID       stream;
    TileIdx        start_tile;
    CacheTileCount num_tiles;
    StopToken      st_rank;
} CacheRefBody deriving (Bits, Eq, FShow);

// The provisos are the width check: if CacheRefBody ever outgrows Ref_Inner,
// these fail to compile instead of silently truncating a chunk descriptor
// into an address that aliases another chunk.
function Ref_Inner packCacheRef(CacheRefBody b)
    provisos (Add#(SizeOf#(CacheRefBody), _pad, SizeOf#(Ref_Inner)));
    return zeroExtend(pack(b));
endfunction

function CacheRefBody unpackCacheRef(Ref_Inner r)
    provisos (Add#(SizeOf#(CacheRefBody), _pad, SizeOf#(Ref_Inner)));
    return unpack(truncate(r));
endfunction

// ================================================================
// L1 <-> MemoryUnit request/response types
// ================================================================

typedef struct {
    VirtualAddr addr;
    Bool        markDead;
} L1ReadReq deriving (Bits, Eq, FShow);

typedef struct {
    VirtualAddr addr;
    CacheTile   data;
} L1WriteReq deriving (Bits, Eq, FShow);

// ================================================================
// L1 <-> L2 request/response types (line granularity)
// ================================================================

typedef enum {
    CacheReq_Read,
    CacheReq_Write
} CacheReqType deriving (Bits, Eq, FShow);

typedef struct {
    CacheReqType                     reqType;
    VirtualAddr                      addr;
    Vector#(lineSize, CacheTile)     data;
    Bit#(lineSize)                   deadMask;
} CacheLineReq#(numeric type lineSize) deriving (Bits, Eq, FShow);

typedef struct {
    Vector#(lineSize, CacheTile)  data;
} CacheLineResp#(numeric type lineSize) deriving (Bits, Eq, FShow);

// ================================================================
// AXI parameters for the two off-chip buses
// ================================================================

typedef SizeOf#(Tile) AXI_Data_Width;
typedef 32 AXI_Meta_Width;

typedef 4  AXI_Id_Width;
typedef 64 AXI_Addr_Width;
typedef 0  AXI_User_Width;

// ================================================================
// Off-chip virtual page number field widths
//
// VPN = { stream id, compute type, page within stream }. OC_MAX_VIRT_PAGES
// must be at least 2^(sum of these three), or distinct streams collide.
// OC_VPN_ID_BITS=7 covers MAX_STREAM_IDS_PER_TYPE (105) exactly; a stream id
// at or above 128 within one compute type would alias.
// ================================================================

typedef 7  OC_VPN_ID_BITS;
typedef SizeOf#(ComputeType) OC_VPN_CT_BITS;
typedef 12 OC_VPN_PAGE_BITS;

// Tile metadata sideband carried on the narrow AXI bus. Widths derive from
// the StopToken/TileSt typedefs so widening STOP_TOKEN_C cannot silently
// drop the high bits of a stop level in off-chip round trips.
typedef struct {
    TileSt    t_st;
    StopToken st;
} TileMeta deriving (Bits, Eq, FShow);

function Bit#(AXI_Meta_Width) packTileMeta(StopToken st, TileSt t_st)
    provisos (Add#(SizeOf#(TileMeta), _pad, AXI_Meta_Width));
    return zeroExtend(pack(TileMeta { t_st: t_st, st: st }));
endfunction

function Tuple2#(StopToken, TileSt) unpackTileMeta(Bit#(AXI_Meta_Width) meta)
    provisos (Add#(SizeOf#(TileMeta), _pad, AXI_Meta_Width));
    TileMeta m = unpack(truncate(meta));
    return tuple2(m.st, m.t_st);
endfunction

endpackage
