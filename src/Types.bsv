package Types;

import Parameters::*;
import Vector::*;

typedef UInt#(32) StopToken;
typedef Int#(16) Scalar;

typedef 4 TILE_SIZE;
typedef TMul#(TILE_SIZE, TILE_SIZE) TILE_SIZE_SQUARE;
typedef Bit#(TMul#(TILE_SIZE, TMul#(TILE_SIZE, SizeOf#(Scalar)))) Tile;
typedef Bit#(TMul#(TILE_SIZE, TMul#(TILE_SIZE, SizeOf#(Scalar)))) Selector;

function Tile scalar_to_tile(Scalar s);
    Vector#(TMul#(TILE_SIZE, TILE_SIZE), Scalar) v = replicate(s);
    return unpack(pack(v));
endfunction

typedef 32 SCALAR_W;       // bits per Scalar (e.g., Int#(32))
typedef 32 STOPTOKEN_W;    // bits in StopToken

typedef Bit#(2) Dir;

/*
function Tile add_tile (Tile a, Tile b);
    for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) begin
        for (Integer j = 0; j < valueOf(TILE_SIZE); j = j + 1) begin
            a[i][j] = a[i][j] + b[i][j];
        end
    end
    return a;
endfunction

function Tile sub_tile (Tile a, Tile b);
    for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) begin
        for (Integer j = 0; j < valueOf(TILE_SIZE); j = j + 1) begin
            a[i][j] = a[i][j] - b[i][j];
        end
    end
    return a;
endfunction

function Tile mul_tile (Tile a, Tile b);
    for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) begin
        for (Integer j = 0; j < valueOf(TILE_SIZE); j = j + 1) begin
            a[i][j] = a[i][j] * b[i][j];
        end
    end
    return a;
endfunction

function Tile div_tile (Tile a, Tile b);
    for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) begin
        for (Integer j = 0; j < valueOf(TILE_SIZE); j = j + 1) begin
            a[i][j] = a[i][j] / b[i][j];
        end
    end
    return a;
endfunction
*/

// a * b^T
/*
function Tile matmul_t_tile(Tile a, Tile b);
    Tile result = replicate(replicate(0));
    for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) begin
        for (Integer j = 0; j < valueOf(TILE_SIZE); j = j + 1) begin
            Scalar sum = 0;
            for (Integer k = 0; k < valueOf(TILE_SIZE); k = k + 1) begin
                sum = sum + a[i][k] * b[j][k];
            end
            result[i][j] = sum;
        end
    end
    return result;
endfunction
*/

// import "BDPI" function Tile matmul_t_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile add_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile sub_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile mul_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile div_tile_c(Tile a, Tile b, Int#(32) tile_size);
// import "BDPI" function Tile silu_tile_c(Tile a, Int#(32) tile_size);

function Tile matmul_t_tile(Tile a, Tile b);
    Tile a_packed = pack(a);
    Tile b_packed = pack(b);

    // let v = matmul_t_tile_c(a_packed, b_packed, fromInteger(valueOf(TILE_SIZE)));

    return a;
endfunction

function Tile add_tile(Tile a, Tile b);
    Tile a_packed = pack(a);
    Tile b_packed = pack(b);

    // let v = add_tile_c(a_packed, b_packed, fromInteger(valueOf(TILE_SIZE)));

    return a;
endfunction

function Tile sub_tile(Tile a, Tile b);
    Tile a_packed = pack(a);
    Tile b_packed = pack(b);

    // let v = sub_tile_c(a_packed, b_packed, fromInteger(valueOf(TILE_SIZE)));

    return a;
endfunction

function Tile mul_tile(Tile a, Tile b);
    Tile a_packed = pack(a);
    Tile b_packed = pack(b);

    // let v = mul_tile_c(a_packed, b_packed, fromInteger(valueOf(TILE_SIZE)));

    return a;
endfunction

function Tile div_tile(Tile a, Tile b);
    Tile a_packed = pack(a);
    Tile b_packed = pack(b);

    // let v = div_tile_c(a_packed, b_packed, fromInteger(valueOf(TILE_SIZE)));

    return a;
endfunction

function Tile silu_tile(Tile a);
    Tile a_packed = pack(a);
    // let v = silu_tile_c(a_packed, fromInteger(valueOf(TILE_SIZE)));
    return a;
endfunction

function Tile retile_row_tile(Tile a, Tile b);
    return a;
endfunction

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

typedef UInt#(16) SubUnitID;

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
    ComputeType compute_type;
    InstructionIdx instruction_idx;
    PortID port_idx;
} Instruction_Ptr deriving (Bits, FShow, Eq);

typedef InstructionIdx StreamID;

// typedef Bit#(0) EndToken;

typedef union tagged {
    Tuple2#(Data, StopToken) Tag_Data;
    Instruction_Ptr Tag_Instruction;
    void Tag_EndToken;
    void Tag_Unblock;
} ChannelMessageBody deriving (Bits, FShow, Eq);

typedef struct {
    ChannelMessage channel_message;
    Maybe#(StreamID) stream_id;
    Maybe#(Coords) target; // For routing purposes
} ChannelMessageWithID deriving (Bits, FShow, Eq);

typedef UInt#(TLog#(NUM_PMUS)) CoordType;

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
