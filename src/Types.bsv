package Types;

import Parameters::*;
import Vector::*;
import FloatingPoint::*;

typedef UInt#(8) StopToken;
typedef Int#(16) Scalar;

typedef 4 TILE_SIZE;
typedef TMul#(TILE_SIZE, TILE_SIZE) TILE_SIZE_SQUARE;
typedef Bit#(TMul#(TILE_SIZE, TMul#(TILE_SIZE, SizeOf#(Scalar)))) Tile;
typedef Bit#(TMul#(TILE_SIZE, TMul#(TILE_SIZE, SizeOf#(Scalar)))) Selector;

// THIS MUST BE CHANGED IN SYNC WITH CPMUGrid.bsv AND grid.c AND types.h
typedef 256 TILE_SIZE_PMU;  
typedef Bit#(384) CMsgBits; // TILE_SIZE_PMU + 128
typedef 384 CmsgBitsWidth;

typedef Vector#(TILE_SIZE, Vector#(TILE_SIZE, FloatingPoint#(8, 7))) BF16Tile;

// function Tile scalar_to_tile(Scalar s);
//     Vector#(TMul#(TILE_SIZE, TILE_SIZE), Scalar) v = replicate(s);
//     return unpack(pack(v));
// endfunction

typedef 16 SCALAR_W;       // bits per Scalar (e.g., Int#(32))
typedef 8 STOPTOKEN_W;    // bits in StopToken

typedef Bit#(2) Dir;

function Tile scalar_to_tile(Scalar s);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Bit#(SCALAR_W) sb = pack(s);
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1)
    out[((i+1)*w)-1 : (i*w)] = sb;
  return out;
endfunction

function Tile add_tile (Tile a, Tile b);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1) begin
    FloatingPoint#(8,7) ax = unpack(a[((i+1)*w)-1 : (i*w)]);
    FloatingPoint#(8,7) bx = unpack(b[((i+1)*w)-1 : (i*w)]);
    out[((i+1)*w)-1 : (i*w)] = pack(ax + bx);
  end
  return out;
endfunction

function Tile sub_tile (Tile a, Tile b);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1) begin
    FloatingPoint#(8,7) ax = unpack(a[((i+1)*w)-1 : (i*w)]);
    FloatingPoint#(8,7) bx = unpack(b[((i+1)*w)-1 : (i*w)]);
    out[((i+1)*w)-1 : (i*w)] = pack(ax - bx);
  end
  return out;
endfunction

function Tile mul_tile (Tile a, Tile b);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1) begin
    FloatingPoint#(8,7) ax = unpack(a[((i+1)*w)-1 : (i*w)]);
    FloatingPoint#(8,7) bx = unpack(b[((i+1)*w)-1 : (i*w)]);
    out[((i+1)*w)-1 : (i*w)] = pack(ax * bx);
  end
  return out;
endfunction

function Tile div_tile (Tile a, Tile b);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1) begin
    FloatingPoint#(8,7) ax = unpack(a[((i+1)*w)-1 : (i*w)]);
    FloatingPoint#(8,7) bx = unpack(b[((i+1)*w)-1 : (i*w)]);
    out[((i+1)*w)-1 : (i*w)] = pack(ax / bx);
  end
  return out;
endfunction

function Tile negate_tile (Tile a);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1) begin
    FloatingPoint#(8,7) ax = unpack(a[((i+1)*w)-1 : (i*w)]);
    out[((i+1)*w)-1 : (i*w)] = pack(-ax);
  end
  return out;
endfunction

// a * b^T
function Tile matmul_t_tile(Tile a, Tile b);
  Integer w  = valueOf(SCALAR_W);
  Integer ts = valueOf(TILE_SIZE);
  Tile out = 0;
  for (Integer i = 0; i < ts; i = i + 1) begin
    for (Integer j = 0; j < ts; j = j + 1) begin
      FloatingPoint#(8,7) sum = 0;
      for (Integer k = 0; k < ts; k = k + 1) begin
        Integer ia = (i*ts + k);
        Integer ib = (j*ts + k); // b^T
        FloatingPoint#(8,7) av = unpack(a[((ia+1)*w)-1 : (ia*w)]);
        FloatingPoint#(8,7) bv = unpack(b[((ib+1)*w)-1 : (ib*w)]);
        sum = sum + (av * bv);
      end
      Integer oi = (i*ts + j);
      out[((oi+1)*w)-1 : (oi*w)] = pack(sum);
    end
  end
  return out;
endfunction

// import "BDPI" function Tile matmul_t_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile add_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile sub_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile mul_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile div_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile silu_tile_c(Tile a, Int#(32) tile_size);

/*
function Tile matmul_tile (Tile a, Tile b);
    Tile result = replicate(replicate(0));
    for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) begin
        for (Integer j = 0; j < valueOf(TILE_SIZE); j = j + 1) begin
            for (Integer k = 0; k < valueOf(TILE_SIZE); k = k + 1) begin
                result[i][j] = result[i][j] + a[i][k] * b[k][j];
            end
        end
    end
    return result;
endfunction
*/

function Bit#(m) resize(Bit#(n) x);
    // TMax#(m,n) is a type‐level max(m,n)
    Bit#(TMax#(m,n)) x_ext = zeroExtend(x);
    Bit#(m)            y   = truncate(x_ext);
    return y;
endfunction

typedef Bit#(32) Ref_Inner;
typedef Tuple2#(Ref_Inner, Bool) Ref; // Reference, deallocate

typedef struct {
    Tile t;
    StopToken st;
} TaggedTile deriving (Bits, Eq, FShow);

typedef SizeOf#(TaggedTile) TaggedTileSize;

typedef union tagged {
    Tile Tag_Tile;
    Ref Tag_Ref;
    Scalar Tag_Scalar;
    Selector Tag_Selector;
} Data deriving (Bits, FShow, Eq);

typedef enum {
    ComputeType_IO, 
    ComputeType_PMU, 
    ComputeType_MMU, 
    ComputeType_CU,
    ComputeType_MU
} ComputeType deriving (Bits, Eq, FShow);

typedef struct {
    UInt#(16) id;
    ComputeType compute_type;
} InstructionIdx deriving (Bits, FShow, Eq);

typedef UInt#(
    TLog#(
        TMax#(
            TMax#(
                TMax#(NUM_INPUTS_PER_PCU, NUM_OUTPUTS_PER_PCU), 
                TMax#(NUM_INPUTS_PER_PMU, NUM_OUTPUTS_PER_PMU)
            ),
            TMax#(
                NUM_SYSTEM_OUTPUTS, 
                NUM_SYSTEM_INPUTS)
        )
    )
) PortID;

// typedef enum {
//     ComputeType_Output,
//     ComputeType_PCU,
//     ComputeType_PMU
// } ComputeType deriving (Bits, Eq, FShow);

typedef struct {
    InstructionIdx instruction_idx;
    PortID port_idx;
} Instruction_Ptr deriving (Bits, FShow, Eq);

typedef InstructionIdx StreamID;

// typedef Bit#(0) EndToken;

typedef union tagged {
    Tuple2#(Data, StopToken) Tag_Data;
    Instruction_Ptr Tag_Instruction;
    void Tag_EndToken;
    StreamID Tag_Unblock;
    void Tag_Divider;
    Tuple3#(Data, StopToken, UInt#(8)) Tag_Inner;
    void Tag_Config;
} ChannelMessageBody deriving (Bits, FShow, Eq);

typedef struct {
    ChannelMessage channel_message;
    Maybe#(StreamID) stream_id;
    Maybe#(Coords) target; // For routing purposes
} ChannelMessageWithID deriving (Bits, FShow, Eq);

typedef UInt#(TLog#(TMax#(NUM_PMUS_X, NUM_PMUS_Y))) CoordType;

typedef struct {
    UInt#(TLog#(SETS)) set;
    FRAME_INDEX frame;
    Coords coords;
} StorageAddr deriving(Bits, Eq, FShow);


typedef struct {
    StorageAddr loc;
    Bool deallocate;
    StopToken st;
    Bit#(TLog#(MAX_ENTRIES)) orig_token;
} LoadState deriving(Bits, Eq);

typedef enum {
    North, 
    South, 
    East, 
    West
} Direction deriving(Bits, Eq, FShow);

typedef struct {
    CoordType x;
    CoordType y;
} Coords deriving(Bits, Eq, FShow);

typedef struct {
    TaggedTile data;
    StorageAddr loc;
    Maybe#(StorageAddr) next;
} DataWithNext deriving(Bits, Eq, FShow);

typedef struct {
    StorageAddr loc;
    Bool deallocate;
} RequestStorageAddr deriving(Bits, Eq, FShow);

typedef struct {
    StorageAddr prev;
    StorageAddr next;
} PrevToNextTag deriving(Bits, Eq, FShow);

typedef union tagged {
    // TODO: Add message types like free space no, free space request, request_data, maybe others?
    StorageAddr Tag_FreeSpaceYes;
    void Tag_FreeSpaceNo;
    DataWithNext Tag_Store;
    DataWithNext Tag_Load;
    void Tag_EndToken;
    StorageAddr Tag_Deallocate;
    RequestStorageAddr Tag_Request_Data;
    PrevToNextTag Tag_Update_Next_Table;
} MessageType deriving(Bits, Eq, FShow);

typedef enum { FromReq, FromLoad } RespTag deriving (Bits, Eq);

typedef struct {
  Dir                 idx;
  StorageAddr         loc;
  Maybe#(StorageAddr) next;
  Bool                deallocate;
} PendingReq deriving (Bits, Eq);

typedef struct {
  StorageAddr         loc;
  Maybe#(StorageAddr) next;
  Bool                deallocate;
  StopToken           st;
  TokID               orig_token;
} LoadMeta deriving (Bits, Eq);

typedef struct {
    StreamID sid;
    PortID pid;
} GlobalPortID deriving (Bits, Eq, FShow);

typedef UInt#(8) MessageCtr;

typedef struct { 
    ChannelMessageBody body;
    GlobalPortID id;
    MessageCtr ctr;
} ChannelMessage deriving (Bits, FShow, Eq);

typedef struct {
    SET_INDEX set;
    FRAME_INDEX frame;
    Bool valid;
} StorageLocation deriving(Bits, Eq);

endpackage
