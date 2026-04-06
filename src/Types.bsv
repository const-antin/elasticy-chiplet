import Parameters::*;
import Vector::*;
import FloatingPoint::*;
import Reconfigurable_Any::*;
import PMUTypes::*;
// #include "src/C_PMU/types.h";

// CMsgBits width must stay consistent with channel message packing (PMUTypes / fabric).
typedef Bit#(CmsgBitsWidth) CMsgBits; 

typedef Vector#(TILE_SIZE, Vector#(TILE_SIZE, FloatingPoint#(8, 7))) BF16Tile;

typedef 16 SCALAR_W;       // bits per Scalar (e.g., Int#(32))
typedef 8 STOPTOKEN_W;    // bits in StopToken

typedef Bit#(2) Dir;

typedef enum {
    NOT_SELECTED,
    SELECTED_BUT_NOT_CONFIGURED,
    CONFIGURED
} ConfiguredState deriving (Bits, Eq, FShow);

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

function Bit#(m) resize(Bit#(n) x);
    // TMax#(m,n) is a type‐level max(m,n)
    Bit#(TMax#(m,n)) x_ext = zeroExtend(x);
    Bit#(m)            y   = truncate(x_ext);
    return y;
endfunction

typedef Bit#(64) Ref_Inner; // packed StorageLocation (was Bit#(32) token ID)
typedef Tuple2#(Ref_Inner, Bool) Ref; // packed location + deallocate flag

typedef SizeOf#(PMUTaggedTile) PMUTaggedTileSize;

typedef union tagged {
    Tile Tag_Tile;
    Ref Tag_Ref;
    Scalar Tag_Scalar;
    void Tag_EndToken;
} Data deriving (Bits, FShow, Eq);

typedef struct {
  UInt#(32)       tag;
  Coords       origin;
  Coords       target;
  PMUTaggedTile   data;
  StorageAddr  loc;
  Bool         has_next;
  StorageAddr  next;
} NoCPayload deriving (Bits, FShow, Eq);

typedef Bit#(8) InnerPosition;

typedef struct {
  Location location;
  UInt#(8) ctr;
} ChannelMessageRequestType deriving (Bits, Eq, FShow);

typedef union tagged {
  Tuple3#(Data, StopToken, EndToken)                Tag_Data;
  Instruction_Ptr                                   Tag_Instruction;
  StreamID                                          Tag_Unblock;
  Tuple4#(Data, StopToken, InnerPosition, EndToken) Tag_Inner;
  ChannelMessageRequestType                         Tag_Request;  // This is to start a new connection.
  ChannelMessageRequestType                         Tag_Terminate;   // This is to cancel a connection.
  void                                              Tag_Divider;
  NoCPayload                                        Tag_NoC;
  Bit#(SizeOf#(Reconfigurable_Any_Config))          Tag_Reconfigurable_Any_Config;
} ChannelMessageBody deriving (Bits, FShow, Eq);

typedef struct {
    ChannelMessage channel_message;
    Maybe#(StreamID) stream_id;
    Maybe#(Coords) target; // For routing purposes
} ChannelMessageWithID deriving (Bits, FShow, Eq);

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

typedef UInt#(8) MessageCtr;

typedef struct { 
    ChannelMessageBody body;
    GlobalPortID id;
    MessageCtr ctr;
} ChannelMessage deriving (Bits, FShow, Eq);

typedef Bit#(SizeOf#(ChannelMessage)) ChannelMessageBits;

function Bool channel_message_inner_stream_end(ChannelMessage m);
    if (m.body matches tagged Tag_Inner .t &&& tpl_4(t) == 1)
        return True;
    else
        return False;
endfunction

function Bool maybe_channel_inner_stream_end(Maybe#(ChannelMessage) mo);
    if (mo matches tagged Valid .m) begin
        return channel_message_inner_stream_end(m);
    end else begin
        return False;
    end
endfunction
