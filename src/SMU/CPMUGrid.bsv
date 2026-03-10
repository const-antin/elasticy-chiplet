package CPMUGrid;
import Types::*; 
import PMU::*; 
import Vector::*; 
import Parameters::*; 
import Configs::*;
import Operation::*;

import "BDPI" function Bool c_grid_noc_can_put_ch (int x, int y);
import "BDPI" function Action c_grid_noc_put_ch (int x, int y, NocChBits m);
import "BDPI" function Bool c_grid_noc_can_get_ch (int x, int y);
import "BDPI" function ActionValue#(NocChBits) c_grid_noc_get_ch (int x, int y);

// Number of 32-bit words needed for the Tile payload (256 bits / 32 = 8)
typedef 256 TILE_SIZE_PMU;
typedef TDiv#(TILE_SIZE_PMU, 32) NOC_CH_TILE_WORDS;

// Total number of 32-bit words in the NoC channel payload
typedef TAdd#(NOC_CH_HEADER_WORDS, NOC_CH_TILE_WORDS) NOC_CH_WORDS;

// Total number of bits in the payload
typedef TMul#(NOC_CH_WORDS, 32) NOC_CH_BITS_WIDTH;

// Bit-vector type for the serialized NoC payload
typedef Bit#(NOC_CH_BITS_WIDTH) NocChBits;

typedef Bit#(32) Word32;

// convenience views into the bitvector as 32-bit words
function Word32 getWord(NocChBits bits, Integer idx);
  return bits[32*idx + 31 : 32*idx];
endfunction

function NocChBits encodeNoCPayload(NoCPayload p);
  Bit#(32) w0  = pack(p.tag);
  Bit#(32) w1  = zeroExtend(pack(p.origin.x));
  Bit#(32) w2  = zeroExtend(pack(p.origin.y));
  Bit#(32) w3  = zeroExtend(pack(p.target.x));
  Bit#(32) w4  = zeroExtend(pack(p.target.y));
  Bit#(32) w5  = zeroExtend(pack(p.data.st));       // StopToken -> 32b
  Bit#(32) w6  = signExtend(pack(p.loc.set));       // int16 -> 32
  Bit#(32) w7  = zeroExtend(pack(p.loc.frame));     // int16 -> 32
  Bit#(32) w8  = zeroExtend(pack(p.loc.coords.x));
  Bit#(32) w9  = zeroExtend(pack(p.loc.coords.y));
  Bit#(32) w10 = p.has_next ? 32'h1 : 32'h0;
  Bit#(32) w11 = signExtend(pack(p.next.set));
//   if (p.next.set == -1) begin 
//     // $display("Encoding next set, next is -1");
//     w11 = 32'hFFFF_FFFF;
//   end
  Bit#(32) w12 = zeroExtend(pack(p.next.frame));
  Bit#(32) w13 = zeroExtend(pack(p.next.coords.x));
  Bit#(32) w14 = zeroExtend(pack(p.next.coords.y));
  Bit#(TILE_SIZE_PMU) tileBits = pack(p.data.t);

  NocChBits bits = 0;
  bits[31:0]               = w0;
  bits[63:32]              = w1;
  bits[95:64]              = w2;
  bits[127:96]             = w3;
  bits[159:128]            = w4;
  bits[191:160]            = w5;
  bits[223:192]            = w6;
  bits[255:224]            = w7;
  bits[287:256]            = w8;
  bits[319:288]            = w9;
  bits[351:320]            = w10;
  bits[383:352]            = w11;
  bits[415:384]            = w12;
  bits[447:416]            = w13;
  bits[479:448]            = w14;

  Integer hdrBits = valueOf(NOC_CH_HEADER_WORDS) * 32;
  bits[hdrBits + valueOf(TILE_SIZE_PMU) - 1 : hdrBits] = tileBits;
  return bits;
endfunction

function NoCPayload decodeNoCPayload(NocChBits bits);
  NoCPayload p;

  let w0  = getWord(bits, 0);
  let w1  = getWord(bits, 1);
  let w2  = getWord(bits, 2);
  let w3  = getWord(bits, 3);
  let w4  = getWord(bits, 4);
  let w5  = getWord(bits, 5);
  let w6  = getWord(bits, 6);
  let w7  = getWord(bits, 7);
  let w8  = getWord(bits, 8);
  let w9  = getWord(bits, 9);
  let w10 = getWord(bits,10);
  let w11 = getWord(bits,11);
  let w12 = getWord(bits,12);
  let w13 = getWord(bits,13);
  let w14 = getWord(bits,14);

  // Tag
  p.tag = unpack(truncate(w0));  // MsgTag

  // origin
  p.origin = Coords{ x: unpack(truncate(w1)), y: unpack(truncate(w2)) };

  // target
  p.target = Coords{ x: unpack(truncate(w3)), y: unpack(truncate(w4)) };

  // StopToken
  StopToken st = unpack(truncate(w5));

  // loc
  p.loc.set       = truncate(unpack(w6));
  p.loc.frame     = unpack(truncate(w7));
  p.loc.coords.x  = unpack(truncate(w8));
  p.loc.coords.y  = unpack(truncate(w9));

  // has_next
  p.has_next = (w10 != 0);

  // next
  p.next.set       = truncate(unpack(w11));
  p.next.frame     = unpack(truncate(w12));
  p.next.coords.x  = unpack(truncate(w13));
  p.next.coords.y  = unpack(truncate(w14));

  // Tile: the rest of bits
  Bit#(TILE_SIZE_PMU) tileBits = bits[ (valueOf(NOC_CH_HEADER_WORDS)*32) + valueOf(TILE_SIZE_PMU) - 1
                                      : (valueOf(NOC_CH_HEADER_WORDS)*32) ];
  Tile t = unpack(tileBits);

  p.data = TaggedTile{ t: t, st: st };

  return p;
endfunction
`include "DebugFlags.bsv"
`ifdef DEBUG_CPMUGRID
`define DEBUG_CPMUGRID_DISPLAY(args) $display args
`else
`define DEBUG_CPMUGRID_DISPLAY(args) if (False) $display args
`endif

// --- Port wire format used only at the C boundary ---
typedef enum { C_DATA, C_TOKEN, C_END } CTag deriving (Bits, Eq);

typedef struct {
    Bit#(32)   tag;
    Bit#(32)   id;         // TOKEN
    UInt#(32)   st;         // DATA/TOKEN
    Bit#(32)    dealloc;    // TOKEN
    Tile       tile;       // used when tag==C_DATA
    // CTag       tag;        // few bits
} CPortMsg deriving (Bits, Eq);

// --------- pack/unpack ----------
function CPortMsg ch2c(ChannelMessage m);
  case (m.body) matches
    tagged Tag_Data .triple: begin
      let d        = tpl_1(triple);
      StopToken st = tpl_2(triple);
      EndToken end_tok = tpl_3(triple);

      CPortMsg pm = CPortMsg { tag: zeroExtend(pack(C_END)), st: 0, id: 0, dealloc: 0, tile: 0 };

      if (end_tok == 1) begin
        pm = CPortMsg { tag: zeroExtend(pack(C_END)), st: 0, id: 0, dealloc: 0, tile: 0 };
      end else begin
        case (d) matches
          tagged Tag_Tile   .t: pm = CPortMsg {
            tag:      zeroExtend(pack(C_DATA)), st: unpack(zeroExtend(pack(st))),
            id:0,     dealloc:0,              tile:t
          };
          tagged Tag_Ref    .r: pm = CPortMsg {
            tag:      zeroExtend(pack(C_TOKEN)), st: unpack(zeroExtend(pack(st))),
            id:       tpl_1(r),
            dealloc:  zeroExtend(pack(tpl_2(r))), // Bool -> Bit#(32)
            tile:0
          };
          tagged Tag_Scalar .*: pm = CPortMsg {
            tag:      zeroExtend(pack(C_END)), st:0,
            id:0,     dealloc:0,                 tile:0
          };
        endcase
      end

      return pm;
    end
    tagged Tag_Instruction .*: return CPortMsg {
      tag:zeroExtend(pack(C_END)), st:0, id:0, dealloc:0, tile:0
    };
  endcase
endfunction

function ChannelMessage c2ch(CMsgBits bits);
    Bit#(32) tag_bits = bits[31:0];        // word[0]: tag
    Bit#(32) id_bits = bits[63:32];       // word[1]: id  
    UInt#(32) st_bits = unpack(bits[95:64]); // word[2]: st (as signed int)  
    Bit#(32) dealloc_bits = bits[127:96];  // word[3]: dealloc
    Bit#(TILE_SIZE_PMU) tile_bits = bits[127 + valueOf(TILE_SIZE_PMU) : 128];  // words[4-11]: tile (256 bits starting at bit 128)

    // Convert tag to CTag enum
    Bit#(2) tag_truncated = truncate(tag_bits);
    CTag t = unpack(tag_truncated);
    
    // $display("BSV: c2ch_raw - tag_bits=0x%08x, t=%0d, st=%0d, id=0x%08x, dealloc=%0d", 
    //          tag_bits, t, st_bits, id_bits, dealloc_bits);
    
    case (t)
        C_DATA: begin
            Tile tile_unpacked = unpack(tile_bits);
            StopToken st = unpack(truncate(pack(st_bits))); // st_bits is already Int#(32) which matches StopToken
            return ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile tile_unpacked, st, 0)};
        end
        C_TOKEN: begin
            Bit#(32) id_truncated = truncate(id_bits);
            Bool deallocate = (dealloc_bits != 0);
            StopToken st = unpack(truncate(pack(st_bits)));
            return ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Ref tuple2(id_truncated, deallocate), st, 0)};
        end
        C_END: begin
            return ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Scalar 0, 0, 1)};
        end
    endcase
endfunction

// BDPI using fixed bitvector
import "BDPI" function ActionValue#(int) c_grid_create       (int w, int h);
import "BDPI" function Action   c_grid_tick_compute ();
import "BDPI" function Action   c_grid_tick_commit  ();
import "BDPI" function Action   c_grid_put_bits(Bit#(32) x, Bit#(32) y, Bit#(32) port, Bit#(32) tag, StopToken st, Bit#(32) id, Bit#(8) dealloc, Bit#(TILE_SIZE_PMU) tile);
import "BDPI" function Bool     c_grid_can_get      (int x,int y,int port);
import "BDPI" function Bool     c_grid_can_put      (int x,int y,int port);
import "BDPI" function ActionValue#(Bit#(CmsgBitsWidth)) c_grid_get_bits (int x,int y,int port);
import "BDPI" function Action   c_grid_tick();
import "BDPI" function Action   c_grid_set_pmu_rank (int y, int x, int rank);

// Pause/Resume support (BDPI): compactly encode Maybe#(StorageAddr)
// Each 64-bit word packs one Maybe#(StorageAddr):
//  bit 0: valid
//  bits [16:1]   : set (zero-extended)
//  bits [32:17]  : frame (zero-extended)
//  bits [48:33]  : x (zero-extended)
//  bits [64:49]  : y (zero-extended)
// c_grid_pause_bits returns 512 bits:
//   [63:0]=stored, [127:64]=loaded, [159:128]=token_counter,
//   [191:160]=store_tok, [223:192]=store_tok_valid,
//   [287:224]=sb_first, [319:288]=store_origin_packed, [351:320]=rank(low 8b)|input_token_st(next 8b),
//   [383:352]=saved_token_id, [415:384]=saved_token_flags,
//   [447:416]=cross_token_id, [479:448]=cross_token_flags,
//   [511:480]=resume_orig_token
import "BDPI" function Action c_grid_reset_store_state (int y, int x);
import "BDPI" function ActionValue#(Bit#(512)) c_grid_pause_bits (int y, int x);
import "BDPI" function Action c_grid_resume_bits (int y, int x,
                                                  Bit#(32) stored_lo, Bit#(32) stored_hi,
                                                  Bit#(32) loaded_lo, Bit#(32) loaded_hi,
                                                  Bit#(32) token_counter,
                                                  Bit#(32) store_tok, Bit#(32) store_tok_valid,
                                                  Bit#(32) sb_first_lo, Bit#(32) sb_first_hi,
                                                  Bit#(32) store_origin_packed,
                                                  Bit#(32) rank,
                                                  Bit#(32) saved_token_id,
                                                  Bit#(32) saved_token_flags,
                                                  Bit#(32) cross_token_id,
                                                  Bit#(32) cross_token_flags,
                                                  Bit#(32) resume_orig_token);

function Bit#(64) packStorageAddrMaybe(Maybe#(StorageAddr) m);
  Bit#(64) w = 0;
  case (m) matches
    tagged Valid .a: begin
      Bit#(16) set16   = signExtend(pack(a.set));
      Bit#(16) frame16 = zeroExtend(pack(a.frame));
      Bit#(16) x16     = zeroExtend(pack(a.coords.x));
      Bit#(16) y16     = zeroExtend(pack(a.coords.y));
      w = (1)
        | (zeroExtend(set16)   << 1)
        | (zeroExtend(frame16) << 17)
        | (zeroExtend(x16)     << 33)
        | (zeroExtend(y16)     << 49);
    end
    tagged Invalid: w = 0;
  endcase
  return w;
endfunction

function Maybe#(StorageAddr) unpackStorageAddrMaybe(Bit#(64) w);
  Bool valid = (w[0] == 1'b1);
  let rv = tagged Invalid;
  if (valid) begin
    StorageAddr a = StorageAddr {
        set:    unpack(truncate(w[16:1])),
        frame:  unpack(truncate(w[32:17])),
        coords: Coords { x: unpack(truncate(w[48:33])), y: unpack(truncate(w[63:49])) }
    };
    rv = tagged Valid a;
  end
  return rv;
endfunction

function ActionValue#(BufferizeState) c_grid_pause(int y, int x);
  actionvalue
    Bit#(512) bits <- c_grid_pause_bits(y, x);
    Bit#(64) stored_bits = bits[63:0];
    Bit#(64) loaded_bits = bits[127:64];
    Bit#(32) token_counter_bits = bits[159:128];
    Bit#(32) store_tok_bits = bits[191:160];
    Bit#(32) store_tok_valid_bits = bits[223:192];
    Bit#(64) sb_first_bits = bits[287:224];
    Bit#(32) store_origin_packed = bits[319:288];
    Bit#(32) rank_word = bits[351:320];
    Bit#(8) rank_paused = truncate(rank_word);
    Bit#(8) input_token_st_paused = truncate(rank_word[15:8]);
    Bit#(32) saved_token_id = bits[383:352];
    Bit#(32) saved_token_flags = bits[415:384];
    Bit#(32) cross_token_id = bits[447:416];
    Bit#(32) cross_token_flags = bits[479:448];
    Bit#(32) resume_orig_token = bits[511:480];
    BufferizeState st = BufferizeState {
      stored_loc_paused: unpackStorageAddrMaybe(stored_bits),
      loaded_loc_paused: unpackStorageAddrMaybe(loaded_bits),
      token_counter_paused: unpack(token_counter_bits),
      rank_count: 0,
      store_tok_paused: unpack(store_tok_bits),
      store_tok_valid_paused: (store_tok_valid_bits != 0),
      sb_first_paused: unpackStorageAddrMaybe(sb_first_bits),
      store_origin_x: unpack(store_origin_packed[15:0]),
      store_origin_y: unpack(store_origin_packed[31:16]),
      rank_paused: unpack(rank_paused),
      input_token_st_paused: unpack(input_token_st_paused),
      saved_token_id: unpack(saved_token_id),
      saved_token_flags: unpack(saved_token_flags),
      cross_token_id: unpack(cross_token_id),
      cross_token_flags: unpack(cross_token_flags),
      resume_orig_token: unpack(resume_orig_token)
    };
    return st;
  endactionvalue
endfunction

function Action c_grid_resume(int y, int x, BufferizeState bst);
  action
    Bit#(64) s = packStorageAddrMaybe(bst.stored_loc_paused);
    Bit#(64) l = packStorageAddrMaybe(bst.loaded_loc_paused);
    Bit#(64) sb = packStorageAddrMaybe(bst.sb_first_paused);
    Bit#(32) origin_packed = zeroExtend(pack(bst.store_origin_x)) | (zeroExtend(pack(bst.store_origin_y)) << 16);
    Bit#(32) rank_packed = zeroExtend(pack(bst.rank_paused)) | (zeroExtend(pack(bst.input_token_st_paused)) << 8);
    c_grid_resume_bits(y, x,
      truncate(s), truncate(s >> 32),
      truncate(l), truncate(l >> 32),
      pack(bst.token_counter_paused),
      pack(bst.store_tok_paused),
      bst.store_tok_valid_paused ? 32'h1 : 32'h0,
      truncate(sb), truncate(sb >> 32),
      origin_packed,
      rank_packed,
      pack(bst.saved_token_id),
      pack(bst.saved_token_flags),
      pack(bst.cross_token_id),
      pack(bst.cross_token_flags),
      pack(bst.resume_orig_token));
  endaction
endfunction

// One proxy cell (unchanged API)
module mkCPMUCell#(Integer x, Integer y) (PMU_IFC);
  interface Operation_IFC operation;
    method Action put(Int#(32) i, ChannelMessage m);
        let pm = ch2c(m);
        if (i == 0) begin
            c_grid_put_bits(fromInteger(x), fromInteger(y), 0, pm.tag, unpack(truncate(pack(pm.st))), pm.id, truncate(pm.dealloc), pm.tile);
        end else begin
            c_grid_put_bits(fromInteger(x), fromInteger(y), 1, pm.tag, unpack(truncate(pack(pm.st))), pm.id, truncate(pm.dealloc), pm.tile);
        end
    endmethod
    method ActionValue#(ChannelMessage) get(Int#(32) i);
        if (i == 0) begin
            CMsgBits bits <- c_grid_get_bits(fromInteger(x), fromInteger(y), 0);
            return c2ch(bits);
        end else begin
            CMsgBits bits <- c_grid_get_bits(fromInteger(x), fromInteger(y), 1);
            return c2ch(bits);
        end
    endmethod
  endinterface

  method Action put_data(ChannelMessage m) if (c_grid_can_put(fromInteger(x), fromInteger(y), 0));
    case (m.body) matches
      tagged Tag_Data .triple: begin
        let st = tpl_2(triple);
        let end_tok = tpl_3(triple);
        `DEBUG_CPMUGRID_DISPLAY(("PMU %0d,%0d put data with stop token %d end_tok %d", x, y, st, end_tok));
      end
      default: begin
        `DEBUG_CPMUGRID_DISPLAY(("PMU %0d,%0d put data (not Tag_Data)", x, y));
      end
    endcase
    let pm = ch2c(m);
    c_grid_put_bits(fromInteger(x), fromInteger(y), 0, pm.tag, unpack(truncate(pack(pm.st))), pm.id, truncate(pm.dealloc), pm.tile);
  endmethod
  method ActionValue#(ChannelMessage) get_token() if (c_grid_can_get(fromInteger(x), fromInteger(y), 0));
    CMsgBits bits <- c_grid_get_bits(fromInteger(x), fromInteger(y), 0);
    
    // Debug: Show what we received
    `DEBUG_CPMUGRID_DISPLAY(("BSV: Raw words received:"));
    for (Integer i = 0; i < 4; i = i + 1) begin
        Bit#(32) word = bits[31+i*32:i*32];
        `DEBUG_CPMUGRID_DISPLAY(("  word[%0d] = 0x%08x", i, word));
    end
    
    // Skip the problematic unpack() and work directly with raw bits
    let result = c2ch(bits);
    
    // Debug: Show what we extracted
    case (result.body) matches
        tagged Tag_Data .triple: begin
            let d = tpl_1(triple);
            let st = tpl_2(triple);
            let end_tok = tpl_3(triple);
            case (d) matches
                tagged Tag_Ref .r: begin
                    `DEBUG_CPMUGRID_DISPLAY(("SUCCESS: Extracted TOKEN - id=%0d, dealloc=%0d, st=%0d end_tok=%0d",
                             tpl_1(r), tpl_2(r), st, end_tok));
                end
                tagged Tag_Tile .t: begin
                    `DEBUG_CPMUGRID_DISPLAY(("SUCCESS: Extracted DATA - st=%0d end_tok=%0d", st, end_tok));
                end
                default: begin
                    `DEBUG_CPMUGRID_DISPLAY(("SUCCESS: Extracted other data type"));
                end
            endcase
        end
        default: begin
            `DEBUG_CPMUGRID_DISPLAY(("SUCCESS: Extracted other message type"));
        end
    endcase
    
    return result;
  endmethod
  method Action put_token(ChannelMessage m) if (c_grid_can_put(fromInteger(x), fromInteger(y), 1));
    // case (m) matches
    //   tagged Tag_Data .pair: begin
    //     let d  = tpl_1(pair);
    //     case (d) matches
    //         tagged Tag_Ref .r: begin
    //             $display("PMU %0d,%0d put token %d", x, y, r);
    //         end
    //         default: begin
    //             $display("PMU %0d,%0d put token (not Tag_Ref)", x, y);
    //         end
    //     endcase
    //   end
    //   tagged Tag_EndToken .pair: begin
    //     $display("PMU %0d,%0d put token end token", x, y);
    //   end
    //   default: begin
    //     $display("PMU %0d,%0d put token (not Tag_Data)", x, y);
    //   end
    // endcase
    let pm = ch2c(m);
    c_grid_put_bits(fromInteger(x), fromInteger(y), 1, pm.tag, unpack(truncate(pack(pm.st))), pm.id, truncate(pm.dealloc), pm.tile);
  endmethod
  method ActionValue#(ChannelMessage) get_data() if (c_grid_can_get(fromInteger(x), fromInteger(y), 1));
    CMsgBits bits <- c_grid_get_bits(fromInteger(x), fromInteger(y), 1);
    return c2ch(bits);  // Use raw bits instead of unpack(bits)
  endmethod

  method Int#(32) get_cycle_count(); return 0; endmethod
endmodule


// Whole-grid constructor: drop-in for mkPMUGrid
module mkCPMUGrid(Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)));
  Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus = newVector;

  // Ensure C grid is created as a runtime side-effect (not optimized away)
  Reg#(Bool) rg_inited <- mkReg(False);
  Reg#(int)  rg_dummy  <- mkReg(0);

  (* no_implicit_conditions *)
  rule init_grid (!rg_inited);
    let res <- c_grid_create(fromInteger(valueOf(NUM_PMUS_X)), fromInteger(valueOf(NUM_PMUS_Y)));
    rg_dummy  <= res;
    rg_inited <= True;
  endrule

  // 2D vector of cells - created during elaboration when C grid exists
  for (Integer y = 0; y < valueOf(NUM_PMUS_Y); y = y + 1) begin
    pmus[y] = newVector;
    for (Integer x = 0; x < valueOf(NUM_PMUS_X); x = x + 1) begin
      pmus[y][x] <- mkCPMUCell(x, y);
    end
  end

  // one global tick per cycle (compute then commit)
  (* fire_when_enabled, no_implicit_conditions *)
  rule tick_grid (rg_inited);
    c_grid_tick_compute();
    c_grid_tick_commit();
    c_grid_tick();
  endrule

  return pmus;
endmodule
endpackage
