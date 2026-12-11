import Parameters::*;
import Vector::*;
import FloatingPoint::*;
`ifdef RTL_FREEZE
import BF16Arithmetic::*;
`endif
import Reconfigurable_Any::*;
import PMUTypes::*;
typedef SizeOf#(Scalar) SCALAR_W;       // bits per Scalar (e.g., Int#(32))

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
  // Int#(1) addition is modulo two independently in each tile lane.
  // Skip constructing 256 scalar expressions for the one-bit simulation mode.
  if (valueOf(SCALAR_W) == 1) return a ^ b;
  else begin
    Integer w = valueOf(SCALAR_W);
    Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
    Tile out = 0;
    for (Integer i = 0; i < n; i = i + 1) begin
      Scalar ax = unpack(a[((i+1)*w)-1 : (i*w)]);
      Scalar bx = unpack(b[((i+1)*w)-1 : (i*w)]);
      `ifdef RTL_FREEZE
      out[((i+1)*w)-1 : (i*w)] = bf16Add(pack(ax), pack(bx));
`else
      out[((i+1)*w)-1 : (i*w)] = pack(ax + bx);
`endif
    end
    return out;
  end
endfunction

function Tile physical_tile (Tile a, Tile b);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1) begin
    Scalar ax = unpack(a[((i+1)*w)-1 : (i*w)]);
    Scalar bx = unpack(b[((i+1)*w)-1 : (i*w)]);
    `ifdef RTL_FREEZE
      out[((i+1)*w)-1 : (i*w)] = bf16Sub(pack(ax), pack(bx));
`else
      out[((i+1)*w)-1 : (i*w)] = pack(ax - bx);
`endif
  end
  return out;
endfunction

function Tile mul_tile (Tile a, Tile b);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1) begin
    Scalar ax = unpack(a[((i+1)*w)-1 : (i*w)]);
    Scalar bx = unpack(b[((i+1)*w)-1 : (i*w)]);
    `ifdef RTL_FREEZE
      out[((i+1)*w)-1 : (i*w)] = bf16Mul(pack(ax), pack(bx));
`else
      out[((i+1)*w)-1 : (i*w)] = pack(ax * bx);
`endif
  end
  return out;
endfunction

function Tile div_tile (Tile a, Tile b);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1) begin
    Scalar ax = unpack(a[((i+1)*w)-1 : (i*w)]);
    Scalar bx = unpack(b[((i+1)*w)-1 : (i*w)]);
    `ifdef RTL_FREEZE
      out[((i+1)*w)-1 : (i*w)] = bf16Div(pack(ax), pack(bx));
`else
      out[((i+1)*w)-1 : (i*w)] = pack(ax / bx);
`endif
  end
  return out;
endfunction

function Tile negate_tile (Tile a);
  Integer w = valueOf(SCALAR_W);
  Integer n = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Tile out = 0;
  for (Integer i = 0; i < n; i = i + 1) begin
    Scalar ax = unpack(a[((i+1)*w)-1 : (i*w)]);
    `ifdef RTL_FREEZE
    out[((i+1)*w)-1 : (i*w)] = pack(ax) ^ 16'h8000;
`else
    out[((i+1)*w)-1 : (i*w)] = pack(-ax);
`endif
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
`ifdef RTL_FREEZE
      Bit#(16) sum = bf16Dot(a[i*256+255:i*256],b[j*256+255:j*256]);
`else
      Scalar sum = 0;
      for (Integer k = 0; k < ts; k = k + 1) begin
        Integer ia = (i*ts + k);
        Integer ib = (j*ts + k); // b^T
        Scalar av = unpack(a[((ia+1)*w)-1 : (ia*w)]);
        Scalar bv = unpack(b[((ib+1)*w)-1 : (ib*w)]);
        `ifdef RTL_FREEZE
        sum = unpack(bf16Add(pack(sum), bf16Mul(pack(av),pack(bv))));
`else
        sum = sum + (av * bv);
`endif
      end
`endif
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

typedef struct {
  Location location;
  UInt#(8) ctr;
  PortID requester_port; // output port of the requesting unit (for direct response dispatch)
  Location target_location; // physical location of the target (from the requester's config target)
} ChannelMessageRequestType deriving (Bits, Eq, FShow);

typedef struct {
  Location responder_location; // physical location of the responding (target) unit
  PortID requester_port;       // output port on the requester to deliver the response to
} ChannelMessageResponseType deriving (Bits, Eq, FShow);

// Total bits in a reassembled config (largest variant of Reconfigurable_Any_Config).
typedef SizeOf#(Reconfigurable_Any_Config) ReconfigurableAnyConfigBits;

// Number of fragments required to carry a full reconfig (ceiling division).
typedef TDiv#(TAdd#(ReconfigurableAnyConfigBits, TSub#(ReconfigFragmentBits, 1)),
              ReconfigFragmentBits)
        MaxReconfigFragments;

typedef struct {
    UInt#(8)                    idx;
    UInt#(8)                    total;
    Bit#(ReconfigFragmentBits)  payload;
} ReconfigFragment deriving (Bits, FShow, Eq);

typedef union tagged {
  Tuple3#(Data, StopToken, TileSt)                  Tag_Data;
  ChannelMessageRequestType                         Tag_Request;
  ChannelMessageRequestType                         Tag_Terminate;
  ChannelMessageResponseType                        Tag_Response;
  ReconfigFragment                                  Tag_Reconfig_Fragment;
  void Tag_EndToken;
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

typedef struct { 
    ChannelMessageBody body;
    GlobalPortID id;
} ChannelMessage deriving (Bits, FShow, Eq);

typedef Bit#(SizeOf#(ChannelMessage)) ChannelMessageBits;

// Split a packed Reconfigurable_Any_Config into MaxReconfigFragments
// ChannelMessages.  The receiver re-assembles via the Tag_Reconfig_Fragment
// path; last fragment is zero-padded if the config does not divide evenly.
function Vector#(MaxReconfigFragments, ChannelMessage)
    splitReconfigToFragments(Reconfigurable_Any_Config cfg,
                             GlobalPortID id);
    Bit#(TMul#(MaxReconfigFragments, ReconfigFragmentBits)) padded =
        zeroExtend(pack(cfg));
    Vector#(MaxReconfigFragments, Bit#(ReconfigFragmentBits)) chunks =
        unpack(padded);
    UInt#(8) total = fromInteger(valueOf(MaxReconfigFragments));
    Vector#(MaxReconfigFragments, ChannelMessage) frags = newVector;
    for (Integer i = 0; i < valueOf(MaxReconfigFragments); i = i + 1)
        frags[i] = ChannelMessage {
            body: tagged Tag_Reconfig_Fragment ReconfigFragment {
                idx:     fromInteger(i),
                total:   total,
                payload: chunks[i]
            },
            id:  id
        };
    return frags;
endfunction

// End of stream is signalled by a standalone Tag_EndToken message that arrives
// AFTER the last data element (it used to ride as an EndToken field on the last
// Tag_Data beat). Single definition shared by the handshake units so
// the three copies of this predicate cannot drift apart again.
function Bool channel_message_stream_end(ChannelMessage m);
    if (m.body matches tagged Tag_EndToken)
        return True;
    else
        return False;
endfunction

// Retained name for existing call sites; the tag is channel-agnostic now, so
// this is just an alias for channel_message_stream_end.
function Bool channel_message_inner_stream_end(ChannelMessage m);
    return channel_message_stream_end(m);
endfunction

function Bool maybe_channel_inner_stream_end(Maybe#(ChannelMessage) mo);
  if (mo matches tagged Valid .m &&& m.body matches tagged Tag_EndToken) begin
    return True;
  end else begin
    return False;
  end
endfunction
