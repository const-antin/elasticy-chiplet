package CPMUGrid;
import Types::*; import PMU::*; import Vector::*; import Parameters::*; import Operation::*;

// --- Port wire format used only at the C boundary ---
typedef enum { C_DATA, C_TOKEN, C_END } CTag deriving (Bits, Eq);

typedef struct {
    Bit#(32)   tag;
    // CTag       tag;        // few bits
    Tile       tile;       // used when tag==C_DATA
    StopToken  st;         // DATA/TOKEN
    Bit#(32)   id;         // TOKEN
    Bit#(8)       dealloc;    // TOKEN
    Bit#(24)   pad;
} CPortMsg deriving (Bits, Eq);

typedef Bit#(640) CMsgBits; // TODO: Change this to be dynamically sized

// --------- pack/unpack ----------
function CPortMsg ch2c(ChannelMessage m);
  case (m) matches
    tagged Tag_Data .pair: begin
      let d  = tpl_1(pair);
      let st = tpl_2(pair);
      case (d) matches
        tagged Tag_Tile   .t: return CPortMsg {
          tag:      zeroExtend(pack(C_DATA)),  tile:t, st:st,
          id:0,     dealloc:0,                 pad:0
        };
        tagged Tag_Ref    .r: return CPortMsg {
          tag:      zeroExtend(pack(C_TOKEN)), tile:0, st:st,
          id:       tpl_1(r),
          dealloc:  zeroExtend(pack(tpl_2(r))), // Bool -> Bit#(8)
          pad:0
        };
        tagged Tag_Scalar .*: return CPortMsg {
          tag:      zeroExtend(pack(C_END)),   tile:0, st:0,
          id:0,     dealloc:0,                 pad:0
        };
      endcase
    end
    tagged Tag_Instruction .*: return CPortMsg {
      tag:zeroExtend(pack(C_END)), tile:0, st:0, id:0, dealloc:0, pad:0
    };
    tagged Tag_EndToken   .*: begin
        return CPortMsg {
            tag:zeroExtend(pack(C_END)), tile:0, st:0, id:0, dealloc:0, pad:0
        };
    end
  endcase
endfunction

function ChannelMessage c2ch(CPortMsg p);
  let t = unpack(truncate(p.tag)); // Bit#(32) -> Bit#(2) -> CTag
  case (t)
    C_DATA:  return tagged Tag_Data tuple2(tagged Tag_Tile p.tile, p.st);
    C_TOKEN: return tagged Tag_Data
                    tuple2(tagged Tag_Ref tuple2(truncate(p.id), (p.dealloc != 0)), p.st);
    C_END:   return tagged Tag_EndToken (?);
  endcase
endfunction

// BDPI using fixed bitvector
import "BDPI" function int      c_grid_create       (int w, int h);
import "BDPI" function Action   c_grid_tick_compute ();
import "BDPI" function Action   c_grid_tick_commit  ();
import "BDPI" function Action   c_grid_put_bits     (CMsgBits bits, int x,int y,int port);
import "BDPI" function Bool     c_grid_can_get      (int x,int y,int port);
import "BDPI" function Bool     c_grid_can_put      (int x,int y,int port);
import "BDPI" function CMsgBits c_grid_get_bits     (int x,int y,int port);
import "BDPI" function Action   c_grid_tick();
import "BDPI" function void     c_grid_set_pmu_rank (int x, int y, int rank);

// One proxy cell (unchanged API)
module mkCPMUCell#(Integer x, Integer y) (PMU_IFC);
  interface Operation_IFC operation;
    method Action put(Int#(32) i, ChannelMessage m);
    //if (c_grid_can_put(fromInteger(x), fromInteger(y), (i==0)?0:1));
        let pm = ch2c(m);
        c_grid_put_bits(pack(pm), fromInteger(x), fromInteger(y), (i==0)?0:1);
    endmethod
    method ActionValue#(ChannelMessage) get(Int#(32) i);
    // if (c_grid_can_get(fromInteger(x), fromInteger(y), (i==0)?0:1));
      return c2ch(unpack(c_grid_get_bits(fromInteger(x), fromInteger(y), (i==0)?0:1)));
    endmethod
  endinterface

  method Action put_data(ChannelMessage m) if (c_grid_can_put(fromInteger(x), fromInteger(y), 0));
    case (m) matches
      tagged Tag_Data .pair: begin
        let d  = tpl_1(pair);
        let st = tpl_2(pair);
        $display("PMU %0d,%0d put data with stop token %d", x, y, st);
      end
      default: begin
        $display("PMU %0d,%0d put data (not Tag_Data)", x, y);
      end
    endcase
    let pm = ch2c(m);
    $display("BSV->C  PMU[%0d, %0d], tag=%0d  st=%0d  id=%0d  dealloc=%0d  width=%0d",
            x, y, pm.tag, pm.st, pm.id, pm.dealloc, valueOf(SizeOf#(CPortMsg)));
    c_grid_put_bits(pack(pm), fromInteger(x), fromInteger(y), 0);
  endmethod
  method ActionValue#(ChannelMessage) get_token() if (c_grid_can_get(fromInteger(x), fromInteger(y), 0));
    return c2ch(unpack(c_grid_get_bits(fromInteger(x), fromInteger(y), 0)));
  endmethod
  method Action put_token(ChannelMessage m) if (c_grid_can_put(fromInteger(x), fromInteger(y), 1));
    let pm = ch2c(m);
    c_grid_put_bits(pack(pm), fromInteger(x), fromInteger(y), 1);
  endmethod
  method ActionValue#(ChannelMessage) get_data() if (c_grid_can_get(fromInteger(x), fromInteger(y), 1));
    return c2ch(unpack(c_grid_get_bits(fromInteger(x), fromInteger(y), 1)));
  endmethod

  method Int#(32) get_cycle_count(); return 0; endmethod
endmodule


// Whole-grid constructor: drop-in for mkPMUGrid
module mkCPMUGrid(Vector#(NUM_PMUS, Vector#(NUM_PMUS, PMU_IFC)));
  Vector#(NUM_PMUS, Vector#(NUM_PMUS, PMU_IFC)) pmus = newVector;

  let _ = c_grid_create(fromInteger(valueOf(NUM_PMUS)), fromInteger(valueOf(NUM_PMUS)));

  // 2D vector of cells - created during elaboration when C grid exists
  for (Integer y = 0; y < valueOf(NUM_PMUS); y = y + 1) begin
    pmus[y] = newVector;
    for (Integer x = 0; x < valueOf(NUM_PMUS); x = x + 1) begin
      pmus[y][x] <- mkCPMUCell(x, y);
    end
  end

  // one global tick per cycle (compute then commit)
  (* fire_when_enabled, no_implicit_conditions *)
  rule tick_grid;
    c_grid_tick_compute();
    c_grid_tick_commit();
    c_grid_tick();
  endrule

  return pmus;
endmodule
endpackage
