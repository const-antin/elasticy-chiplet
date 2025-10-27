import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import InputAdapter::*;
import StmtFSM::*;
import PreemptionTable::*;
import Operation::*;
import ConfigReg::*;
import IOHelper::*;
import SelectGenHelper::*;

typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS; 

typedef 8 MAX_RANK;

// ================== IO enums & common ==================
typedef enum { IO_AddressReader, IO_AddressWriter, IO_SelectGen } IOKind deriving (Bits, FShow);
typedef enum { AR_Linear, AR_Dynamic, AR_Random } ARMode deriving (Bits, Eq, FShow);
typedef enum { AW_Linear, AW_Dynamic, AW_Random } AWMode deriving (Bits, Eq, FShow);

// ---------- Reader cfg/state ----------
typedef struct {
    // common fields across all reader modes
    PortID  output_idx;
    StopToken rank;
    UInt#(32) shape_multiplier;
    UInt#(32) base_addr;
} AddressReaderCommon deriving (Bits, FShow);

// Per-mode cfgs
typedef struct { } AR_LinearCfg deriving (Bits, FShow);
typedef struct { Int#(32) stride; Int#(32) input_idx; } AR_DynCfg deriving (Bits, FShow);
typedef struct { Int#(32) input_idx; } AR_RandCfg deriving (Bits, FShow);

typedef union tagged {
    AR_LinearCfg Tag_AR_Linear;
    AR_DynCfg    Tag_AR_Dyn;
    AR_RandCfg   Tag_AR_Rand;
} AddressReaderModeCfg deriving (Bits, FShow);

typedef struct {
    ARMode                  mode;
    AddressReaderCommon     common;
    AddressReaderModeCfg    mode_cfg;
} AddressReaderConfig deriving (Bits, FShow);

typedef struct {
    UInt#(32) logical_left;
} AddressReaderState deriving (Bits, FShow);

// ---------- Writer cfg/state ----------
typedef struct { 
    PortID input_idx; 
    PortID output_idx; 
    StopToken rank;
    UInt#(32) base_addr;
} AddressWriterCommon deriving (Bits, FShow);

typedef struct { UInt#(32) shape_multiplier; UInt#(32) base_addr; } AW_LinearCfg deriving (Bits, FShow);
typedef struct { UInt#(32) shape_multiplier; UInt#(32) base_addr; Int#(32) stride; Int#(32) input_idx; } AW_DynCfg deriving (Bits, FShow);
typedef struct { UInt#(32) shape_multiplier; UInt#(32) base_addr; Int#(32) input_idx; } AW_RandCfg deriving (Bits, FShow);

typedef union tagged {
    AW_LinearCfg Tag_AW_Linear;
    AW_DynCfg    Tag_AW_Dyn;
    AW_RandCfg   Tag_AW_Rand;
} AddressWriterModeCfg deriving (Bits, FShow);

typedef struct {
    AWMode                  mode;
    AddressWriterCommon     common;
    AddressWriterModeCfg    mode_cfg;
} AddressWriterConfig deriving (Bits, FShow);

typedef struct {
} AddressWriterState deriving (Bits, FShow);

// ---------- SelectGen cfg/state ----------
typedef struct { Int#(32) input_idx; Int#(32) output_idx; UInt#(32) rank; PortID target_pid; } SelectGenConfig deriving (Bits, FShow);
typedef struct { UInt#(32) debug_counter; } SelectGenState deriving (Bits, FShow);

// ---------- Top-level config/state unions ----------
typedef union tagged {
    AddressReaderConfig  Tag_AR;
    AddressWriterConfig  Tag_AW;
    SelectGenConfig      Tag_SG;
} ReconfigurableIOUnitConfig deriving (Bits, FShow);

typedef union tagged {
    AddressReaderState  Tag_AR;
    AddressWriterState  Tag_AW;
    SelectGenState      Tag_SG;
} ReconfigurableIOUnitState deriving (Bits, FShow);

typedef Tuple2#(Maybe#(ReconfigurableIOUnitConfig), Maybe#(ReconfigurableIOUnitState)) ReconfigurableIOUnitSnapshot;

// ================== Generic child interface ==================
interface ReconfigurableIOUnitChild_IFC#(type cfgT, type stateT);
    method ActionValue#(Maybe#(stateT)) allocate(Tuple2#(Maybe#(cfgT), Maybe#(stateT)) cfg);
    method ActionValue#(Maybe#(stateT)) snapshot();
    method Bool active();
endinterface

// ================== Reader mode children (stubs) ==================
module mkAR_Linear#(Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, UInt#(7) shape_file, UInt#(7) tile_file) 
    (ReconfigurableIOUnitChild_IFC#(AddressReaderConfig, AddressReaderState));

Wire#(Bool) activityWire <- mkDWire(False);

Reg#(Bool) allocated <- mkReg(False);
Reg#(PortID) output_idx <- mkReg(0);
Reg#(StopToken) rank <- mkReg(0);
Reg#(UInt#(32)) shape_multiplier <- mkReg(1);
Reg#(UInt#(32)) base_addr <- mkReg(0);
Reg#(Maybe#(AddressReaderState)) saved_state <- mkReg(tagged Invalid);
Reg#(Bool)  opened      <- mkReg(False);
Reg#(Bool)  shapeReady  <- mkReg(False);
Reg#(Bool)  doneReading <- mkReg(False);

Reg#(Vector#(MAX_RANK, UInt#(32))) shape <- mkReg(replicate(1));
Reg#(Vector#(MAX_RANK, UInt#(32))) idx   <- mkReg(replicate(0));
Reg#(UInt#(32))  logical_left <- mkReg(0);   // number of logical tiles remaining
Reg#(UInt#(32))  sub_in_log   <- mkReg(0);   // 0..shape_multiplier-1

let out = outs[output_idx];

IOReader io <- mkIOReader(shape_file, tile_file);

// --- helpers
function UInt#(32) umin(UInt#(32) a, UInt#(32) b); return (a < b) ? a : b; endfunction
function UInt#(32) product_prefix(Vector#(MAX_RANK, UInt#(32)) v, UInt#(32) rk);
    UInt#(32) p = 1;
    for (Integer i=0; i<valueOf(MAX_RANK); i=i+1)
        if (fromInteger(i) < rk) p = p * v[i]; 
    return p;
endfunction

function StopToken compute_stop(
    Vector#(MAX_RANK, UInt#(32)) idxV,
    Vector#(MAX_RANK, UInt#(32)) shpV,
    UInt#(32) rk);
  StopToken st = 0;
  Bool carry = True;           // we will add +1 to dim 0 after emit
  for (Integer di = 0; di < valueOf(MAX_RANK); di = di + 1) begin
    if (fromInteger(di) < rk) begin
      Bool end_di = (idxV[di] + 1 == shpV[di]);
      if (carry && end_di) st = fromInteger(di + 1);  // largest ending dim so far
      carry = carry && end_di;                         // propagate carry only if rolls
    end
  end
  return st;
endfunction

function Vector#(MAX_RANK, UInt#(32)) bump_idx(
    Vector#(MAX_RANK, UInt#(32)) iV,
    Vector#(MAX_RANK, UInt#(32)) sV,
    UInt#(32) rk);
  Vector#(MAX_RANK, UInt#(32)) o = iV;
  Bool carry = True;
  for (Integer di = 0; di < valueOf(MAX_RANK); di = di + 1) begin
    if (fromInteger(di) < rk && carry) begin
      if (o[di] + 1 < sV[di]) begin
        o[di]  = o[di] + 1;
        carry  = False;
      end else begin
        o[di]  = 0;            // roll and keep carry
      end
    end
  end
  return o;
endfunction

// --- open the file once (hardcode path for now)
(* fire_when_enabled *)
rule init (!opened && allocated);
    io.open("");
    opened <= True;
endrule

// --- read shape once
(* fire_when_enabled *)
rule readShape (opened && !shapeReady);
    let m <- io.readShape();
    if (m matches tagged Valid .sh) begin
        let rk  = tpl_1(sh);
        let dsv = tpl_2(sh);  // Vector#(8, UInt#(32))
        Vector#(MAX_RANK, UInt#(32)) shp = replicate(1);
        for (Integer i = 0; i < valueOf(MAX_RANK); i = i + 1)
            if (fromInteger(i) < rk) shp[i] = dsv[i];
        shape        <= shp;
        idx          <= replicate(0);
        rank         <= truncate(rk);
        logical_left <= product_prefix(shp, rk);
        sub_in_log   <= 0;
        shapeReady   <= True;
        $display("AR_LINEAR: Shape read rk=%0d d0=%0d d1=%0d ..., logical_left=%0d", rk, shp[0], shp[1], logical_left);
    end
endrule

(* fire_when_enabled *)
rule run (opened && allocated && shapeReady && !doneReading);
    Bool activity = False;

    // Stop if nothing left
    if (logical_left == 0) begin
        doneReading <= True;
    end else begin
        // Try read tile
        let mt <- io.readTileAt(base_addr + product_prefix(shape, zeroExtend(rank)) - logical_left);
        if (mt matches tagged Valid .tile) begin
            $display("AR_LINEAR: Read Tile");

            // Compute stoptoken only on last sub-tile of the logical tile
            StopToken st = 0;
            if (sub_in_log + 1 == shape_multiplier) begin
                st = compute_stop(idx, shape, zeroExtend(rank));
            end

            out.enq(ChannelMessage {
                body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st)
            });
            activity = True;

            // advance sub/idx/counters
            if (sub_in_log + 1 == shape_multiplier) begin
                sub_in_log   <= 0;
                idx          <= bump_idx(idx, shape, zeroExtend(rank));
                logical_left <= logical_left - 1;
            end else begin
                sub_in_log <= sub_in_log + 1;
            end
        end
    end

    activityWire <= activity;
endrule

method ActionValue#(Maybe#(AddressReaderState)) allocate(Tuple2#(Maybe#(AddressReaderConfig), Maybe#(AddressReaderState)) mcfg);
    let old = saved_state;
    if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AR_Linear) begin
      allocated  <= True;
      output_idx <= cfg.common.output_idx;
      rank       <= cfg.common.rank;
      shape_multiplier <= cfg.common.shape_multiplier;
      base_addr  <= cfg.common.base_addr;
      doneReading <= False;

      // initialize new saved state (extend with fields when you add real state)
      if (tpl_2(mcfg) matches tagged Valid .cfg2) begin
          logical_left <= cfg2.logical_left;
      end
      shapeReady <= False;
      
    end else begin
      allocated   <= False;
    end

    return old;
endmethod

method ActionValue#(Maybe#(AddressReaderState)) snapshot();
  return tagged Valid AddressReaderState{ logical_left: logical_left };
endmethod

method Bool active() = activityWire;
endmodule

module mkAR_Dynamic#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, UInt#(7) shape_file, UInt#(7) tile_file
  )(ReconfigurableIOUnitChild_IFC#(AddressReaderConfig, AddressReaderState));

  Wire#(Bool) activityWire <- mkDWire(False);

  Reg#(Bool)       allocated       <- mkReg(False);
  Reg#(PortID)     output_idx      <- mkReg(0);
  Reg#(PortID)     pulse_in_idx    <- mkReg(0);
  Reg#(StopToken)  rank            <- mkReg(0);
  Reg#(UInt#(32))  shape_multiplier<- mkReg(1);
  Reg#(UInt#(32))  base_addr       <- mkReg(0);
  Reg#(Int#(32))   stride          <- mkReg(0);   // kept for future use
  Reg#(Maybe#(AddressReaderState)) saved_state   <- mkReg(tagged Invalid);

  Reg#(Bool)  opened      <- mkReg(False);
  Reg#(Bool)  shapeReady  <- mkReg(False);
  Reg#(Bool)  doneReading <- mkReg(False);

  Reg#(Vector#(MAX_RANK, UInt#(32))) shape <- mkReg(replicate(1));
  Reg#(Vector#(MAX_RANK, UInt#(32))) idx   <- mkReg(replicate(0));
  Reg#(UInt#(32))  logical_left <- mkReg(0);
  Reg#(UInt#(32))  sub_in_log   <- mkReg(0);

  let out = outs[output_idx];
  IOReader io <- mkIOReader(shape_file, tile_file);

  function UInt#(32) i2u(Int#(32) x); return unpack(pack(x)); endfunction

    function Vector#(MAX_RANK, UInt#(32)) lin2idx(UInt#(32) lin,
                                                Vector#(MAX_RANK, UInt#(32)) shp,
                                                UInt#(32) rk);
    Vector#(MAX_RANK, UInt#(32)) o = replicate(0);
    UInt#(32) rem = lin;
    for (Integer di=0; di<valueOf(MAX_RANK); di=di+1)
        if (fromInteger(di) < rk) begin
        o[di] = rem % shp[di];
        rem   = rem / shp[di];
        end
    return o;
    endfunction

    function StopToken compute_stop_stride(Vector#(MAX_RANK, UInt#(32)) idxV,
                                        Vector#(MAX_RANK, UInt#(32)) shpV,
                                        UInt#(32) rk, UInt#(32) step);
    StopToken st = 0;
    UInt#(32) carry = step;                   // add 'step' to dim0 with carry
    for (Integer di=0; di<valueOf(MAX_RANK); di=di+1) begin
        if (fromInteger(di) < rk && carry != 0) begin
        UInt#(32) sum = idxV[di] + carry;
        if (sum >= shpV[di]) st = fromInteger(di + 1);
        carry = sum / shpV[di];
        end
    end
    return st;
    endfunction

  // ---- helpers (duplicated from linear for locality) ----
  function UInt#(32) product_prefix(Vector#(MAX_RANK, UInt#(32)) v, UInt#(32) rk);
    UInt#(32) p = 1;
    for (Integer i=0; i<valueOf(MAX_RANK); i=i+1)
      if (fromInteger(i) < rk) p = p * v[i];
    return p;
  endfunction

  // ---- open file once ---
  (* fire_when_enabled *)
  rule init (!opened && allocated);
    io.open("");
    opened <= True;
  endrule

  // ---- read shape once ----
  (* fire_when_enabled *)
  rule readShape (opened && !shapeReady);
    let m <- io.readShape();
    if (m matches tagged Valid .sh) begin
      let rk  = tpl_1(sh);
      let dsv = tpl_2(sh);
      Vector#(MAX_RANK, UInt#(32)) shp = replicate(1);
      for (Integer i = 0; i < valueOf(MAX_RANK); i = i + 1)
        if (fromInteger(i) < rk) shp[i] = dsv[i];
      shape        <= shp;
      idx          <= replicate(0);
      rank         <= truncate(rk);
      logical_left <= product_prefix(shp, rk);
      sub_in_log   <= 0;
      shapeReady   <= True;
      $display("AR_DYNAMIC: Shape rk=%0d d0=%0d d1=%0d ... logical_total=%0d", rk, shp[0], shp[1], product_prefix(shp, rk));
    end
  endrule

  // ---- pulse-gated run: only fire when an input token is present ----
  (* fire_when_enabled *)
  rule run (opened && allocated && shapeReady && !doneReading);
    Bool activity = False;
    $display("AR_DYNAMIC: Pulse received");

    UInt#(32) total = product_prefix(shape, zeroExtend(rank));
    UInt#(32) lin   = total - logical_left;              // current logical tile
    UInt#(32) step  = (stride <= 0) ? 1 : i2u(stride);   // stride >= 1

    if (logical_left == 0) begin
      doneReading <= True;
    end else begin
        $display("AR_DYNAMIC: Read Tile at addr %0d", base_addr + product_prefix(shape, zeroExtend(rank)) - logical_left);
      let addr = base_addr + product_prefix(shape, zeroExtend(rank)) - logical_left;

      let mt <- io.readTileAt(addr);
      if (mt matches tagged Valid .tile) begin
        // consume the pulse only when we successfully emit a tile
        ins[pulse_in_idx].deq;

        StopToken st = 0;
        Vector#(MAX_RANK, UInt#(32)) cur_idx = lin2idx(lin, shape, zeroExtend(rank));
        if (sub_in_log + 1 == shape_multiplier) begin
          st = compute_stop_stride(cur_idx, shape, zeroExtend(rank), step);
        end

        out.enq(ChannelMessage {
          body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st)
        });
        activity = True;

        if (sub_in_log + 1 == shape_multiplier) begin
          UInt#(32) new_lin = lin + step;
          if (new_lin > total) new_lin = total;
          sub_in_log   <= 0;
          idx          <= lin2idx(new_lin, shape, zeroExtend(rank));
          logical_left <= total - new_lin;
        end else begin
          sub_in_log <= sub_in_log + 1;
        end
      end
    end

    activityWire <= activity;
  endrule

  method ActionValue#(Maybe#(AddressReaderState)) allocate(Tuple2#(Maybe#(AddressReaderConfig), Maybe#(AddressReaderState)) mcfg);
    let old = saved_state;

    if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AR_Dynamic) begin
      allocated        <= True;
      output_idx       <= cfg.common.output_idx;
      rank             <= cfg.common.rank;
      shape_multiplier <= cfg.common.shape_multiplier;
      base_addr        <= cfg.common.base_addr;
      doneReading      <= False;
      shapeReady       <= False;

      if (cfg.mode_cfg matches tagged Tag_AR_Dyn .dcfg) begin
        pulse_in_idx <= truncate(unpack(pack(dcfg.input_idx)));
        stride       <= dcfg.stride; // currently unused
      end

      if (tpl_2(mcfg) matches tagged Valid .st) begin
        logical_left <= st.logical_left;
      end
    end else begin
      allocated <= False;
    end

    return old;
  endmethod

  method ActionValue#(Maybe#(AddressReaderState)) snapshot();
    return tagged Valid AddressReaderState{ logical_left: logical_left };
  endmethod

  method Bool active() = activityWire;
endmodule

// ================== Random Reader (address-driven) ==================
module mkAR_Random#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, UInt#(7) shape_file, UInt#(7) tile_file
  )(ReconfigurableIOUnitChild_IFC#(AddressReaderConfig, AddressReaderState));

  Wire#(Bool) activityWire <- mkDWire(False);

  Reg#(Bool)       allocated        <- mkReg(False);
  Reg#(PortID)     output_idx       <- mkReg(0);
  Reg#(PortID)     addr_in_idx      <- mkReg(0);
  Reg#(StopToken)  rank             <- mkReg(0);
  Reg#(UInt#(32))  shape_multiplier <- mkReg(1);
  Reg#(UInt#(32))  base_addr        <- mkReg(0);
  Reg#(Maybe#(AddressReaderState)) saved_state <- mkReg(tagged Invalid);

  Reg#(Bool)  opened      <- mkReg(False);
  Reg#(Bool)  shapeReady  <- mkReg(False);

  // Track sub-tiles if shape_multiplier > 1 (one request -> one sub-tile)
  Reg#(UInt#(32))  sub_in_log <- mkReg(0);

  Reg#(Vector#(MAX_RANK, UInt#(32))) shape <- mkReg(replicate(1));

  let out = outs[output_idx];
  IOReader io <- mkIOReader(shape_file, tile_file);

  // ---- helpers ----
  function UInt#(32) product_prefix(Vector#(MAX_RANK, UInt#(32)) v, UInt#(32) rk);
    UInt#(32) p = 1;
    for (Integer i=0; i<valueOf(MAX_RANK); i=i+1)
      if (fromInteger(i) < rk) p = p * v[i];
    return p;
  endfunction

  function Vector#(MAX_RANK, UInt#(32)) lin2idx(UInt#(32) lin,
                                                Vector#(MAX_RANK, UInt#(32)) shp,
                                                UInt#(32) rk);
    Vector#(MAX_RANK, UInt#(32)) o = replicate(0);
    UInt#(32) rem = lin;
    for (Integer di=0; di<valueOf(MAX_RANK); di=di+1)
      if (fromInteger(di) < rk) begin
        o[di] = rem % shp[di];
        rem   = rem / shp[di];
      end
    return o;
  endfunction

  function StopToken compute_stop_stride(Vector#(MAX_RANK, UInt#(32)) idxV,
                                         Vector#(MAX_RANK, UInt#(32)) shpV,
                                         UInt#(32) rk, UInt#(32) step);
    StopToken st = 0;
    UInt#(32) carry = step;     // simulate +step on dim0 with carry
    for (Integer di=0; di<valueOf(MAX_RANK); di=di+1) begin
      if (fromInteger(di) < rk && carry != 0) begin
        UInt#(32) sum = idxV[di] + carry;
        if (sum >= shpV[di]) st = fromInteger(di + 1);
        carry = sum / shpV[di];
      end
    end
    return st;
  endfunction

  // ---- open file once ----
  (* fire_when_enabled *)
  rule init (!opened && allocated);
    io.open("");
    opened <= True;
  endrule

  // ---- read shape once ----
  (* fire_when_enabled *)
  rule readShape (opened && !shapeReady);
    let m <- io.readShape();
    if (m matches tagged Valid .sh) begin
      let rk  = tpl_1(sh);
      let dsv = tpl_2(sh);
      Vector#(MAX_RANK, UInt#(32)) shp = replicate(1);
      for (Integer i = 0; i < valueOf(MAX_RANK); i = i + 1)
        if (fromInteger(i) < rk) shp[i] = dsv[i];
      shape       <= shp;
      rank        <= truncate(rk);
      sub_in_log  <= 0;
      shapeReady  <= True;
      $display("AR_RANDOM: Shape rk=%0d d0=%0d d1=%0d ... total=%0d",
               rk, shp[0], shp[1], product_prefix(shp, rk));
    end
  endrule

  // ---- one address request -> one tile at base_addr + addr ----
  (* fire_when_enabled *)
  rule run (opened && allocated && shapeReady);
    Bool activity = False;

    let req_msg = ins[addr_in_idx].first;
    UInt#(32) lin = truncate(unpack(pack(req_msg)));          // interpret low 32b as logical index
    let addr = base_addr + lin;
    let mt <- io.readTileAt(addr);

    if (mt matches tagged Valid .tile) begin
      // consume request only on success
      ins[addr_in_idx].deq;

      StopToken st = 0;
      if (sub_in_log + 1 == shape_multiplier) begin
        Vector#(MAX_RANK, UInt#(32)) cur_idx = lin2idx(lin, shape, zeroExtend(rank));
        st = compute_stop_stride(cur_idx, shape, zeroExtend(rank), 1);
      end

      out.enq(ChannelMessage {
        body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st)
      });
      activity = True;

      // advance sub-tile counter (request-per-subtile semantics)
      if (sub_in_log + 1 == shape_multiplier)
        sub_in_log <= 0;
      else
        sub_in_log <= sub_in_log + 1;

      $display("AR_RANDOM: addr=%0d lin=%0d sub=%0d/%0d st=%0d",
               addr, lin, sub_in_log, shape_multiplier, st);
    end

    activityWire <= activity;
  endrule

  method ActionValue#(Maybe#(AddressReaderState)) allocate(Tuple2#(Maybe#(AddressReaderConfig), Maybe#(AddressReaderState)) mcfg);
    let old = saved_state;

    if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AR_Random) begin
      allocated        <= True;
      output_idx       <= cfg.common.output_idx;
      rank             <= cfg.common.rank;
      shape_multiplier <= cfg.common.shape_multiplier;
      base_addr        <= cfg.common.base_addr;
      sub_in_log       <= 0;
      shapeReady       <= False;

      if (cfg.mode_cfg matches tagged Tag_AR_Rand .rcfg) begin
        addr_in_idx <= truncate(unpack(pack(rcfg.input_idx)));
      end
    end else begin
      allocated <= False;
    end

    return old;
  endmethod
  
  method ActionValue#(Maybe#(AddressReaderState)) snapshot();
    return tagged Invalid;
  endmethod

  method Bool active() = activityWire;
endmodule

// ================== Linear Writer ==================
module mkAW_Linear#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,   // unused, kept for symmetry
    UInt#(7) shape_file, UInt#(7) tile_file
  )(ReconfigurableIOUnitChild_IFC#(AddressWriterConfig, AddressWriterState));

  Wire#(Bool) activityWire <- mkDWire(False);

  Reg#(Bool)       allocated        <- mkReg(False);
  Reg#(PortID)     input_idx        <- mkReg(0);
  Reg#(StopToken)  rank             <- mkReg(0);
  Reg#(UInt#(32))  base_addr        <- mkReg(0);
  Reg#(UInt#(32))  shape_multiplier <- mkReg(1);

  Reg#(UInt#(32))  pad_left         <- mkReg(0);   // zeros to emit before first real tile
  Reg#(UInt#(32))  lin              <- mkReg(0);   // logical tile index (post-pad)
  Reg#(UInt#(32))  sub_in_log       <- mkReg(0);   // 0..shape_multiplier-1

  Reg#(UInt#(32))  rk_obs     <- mkReg(0);
  Vector#(MAX_RANK, Reg#(UInt#(32))) dimCnt <- replicateM(mkReg(0));
  Vector#(MAX_RANK, Reg#(UInt#(32))) dimLen <- replicateM(mkReg(0));
  Reg#(StopToken)  cfg_rank         <- mkReg(0);

  Reg#(Bool)      shape_written <- mkReg(False);
  Reg#(UInt#(32)) rk_expect     <- mkReg(0);

  IOEncoder#(Bit#(256)) enc <- mkIOEncoder();      // appends to tiles.hex

  Reg#(Bool) inited <- mkReg(False);

  (* fire_when_enabled *)
  rule init (allocated && !inited);
    $display("Init called");
      enc.init_shape(shape_file);
      enc.init_tiles(tile_file);
      inited <= True;
  endrule

  // pad zeros up to base_addr
  (* fire_when_enabled *)
  rule padZeros (inited && allocated && (pad_left > 0));
    $display("Pad zeros called");
    enc.writeTile(tile_file, 0);
    pad_left <= pad_left - 1;
    activityWire <= True;
    $display("AW_LINEAR: padded zero @ addr=%0d (remain %0d)", base_addr - pad_left, pad_left - 1);
  endrule

  // consume one input tile -> write
  (* fire_when_enabled *)
  rule run (inited && allocated && (pad_left == 0));
    $display("Run called");
    Bool activity = False;
    let m = ins[input_idx].first;

    if (m.body matches tagged Tag_Data .d &&&
        tpl_1(d) matches tagged Tag_Tile .tile) begin
      enc.writeTile(tile_file, tile);
      ins[input_idx].deq;
      activity = True;

      // advance within the logical tile
      let last_sub = (sub_in_log + 1 == shape_multiplier);
      if (last_sub) begin
        // ---- infer shape from stop-token (logical indexing) ----
        StopToken stTok = tpl_2(d);
        UInt#(32) uSt   = zeroExtend(stTok);

        // next observed rank
        UInt#(32) rk_hint = zeroExtend(cfg_rank);
        UInt#(32) rk_next = (uSt > rk_obs) ? uSt : rk_obs;
        if (rk_hint > rk_next) rk_next = rk_hint;

        // local copies
        Vector#(MAX_RANK, UInt#(32)) c  = replicate(0);
        Vector#(MAX_RANK, UInt#(32)) dl = replicate(0);
        for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
          c[i]  = dimCnt[i];
          dl[i] = dimLen[i];
        end
        // count one logical tile along dim0
        c[0] = c[0] + 1;

        // fold carries up to uSt
        for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
          if (uSt >= fromInteger(i+1)) begin
            UInt#(32) len_i = (c[i] == 0) ? 1 : c[i];
            dl[i] = len_i;                 // << update every time
            c[i]  = 0;
            if (fromInteger(i+1) < valueOf(MAX_RANK)) c[i+1] = c[i+1] + 1;
          end
        end

        // commit counters/lengths and rank
        for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
          dimCnt[i] <= c[i];
          dimLen[i] <= dl[i];
        end
        rk_obs <= rk_next;

        // (re)write shape when something new is learned
        let rkE = rk_expect;
        Bool stream_end = (rkE != 0) && (uSt >= rkE);

        if (stream_end && !shape_written) begin
        Vector#(8, UInt#(32)) dimsW = replicate(0);
        for (Integer i=0; i<8; i=i+1) begin
            if (fromInteger(i) < rkE) begin
            // expect all dimLen[0..rkE-1] to be discovered now
            UInt#(32) v = (fromInteger(i) < valueOf(MAX_RANK)) ? dl[i] : 1;
            dimsW[i] = (v == 0) ? 1 : v;   // safety fallback
            end
        end
        enc.writeShape(shape_file, (rkE), dimsW);   // <- write ONCE at stream end
        shape_written <= True;
        $display("AW_LINEAR: FINAL writeShape rank=%0d dims0=%0d dims1=%0d ...", rkE, dimsW[0], dimsW[1]);
        end

        // advance logical index AFTER handling shape
        sub_in_log <= 0;
        lin        <= lin + 1;
      end
      else begin
        sub_in_log <= sub_in_log + 1;
      end

      $display("AW_LINEAR: wrote tile @ addr=%0d  lin=%0d  sub=%0d/%0d",
               base_addr + lin, lin, sub_in_log, shape_multiplier);
    end
    else begin
      ins[input_idx].deq; // drop non-data safely
      activity = True;
    end

    activityWire <= activity;
  endrule

  method ActionValue#(Maybe#(AddressWriterState)) allocate(
      Tuple2#(Maybe#(AddressWriterConfig), Maybe#(AddressWriterState)) mcfg);
    if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AW_Linear) begin
      allocated        <= True;
      input_idx        <= cfg.common.input_idx;
      rank             <= cfg.common.rank;
      base_addr        <= cfg.common.base_addr;
      lin              <= 0;
      sub_in_log       <= 0;
      rk_expect     <= zeroExtend(cfg.common.rank);  // REQUIRED to detect end-of-stream
      shape_written <= False;
      inited <= False;

      if (cfg.mode_cfg matches tagged Tag_AW_Linear .lcfg) begin
        shape_multiplier <= lcfg.shape_multiplier;
      end

      // plan to output base_addr zeros first
      pad_left <= cfg.common.base_addr;
      $display("Allocate called");
    end else begin
      allocated <= False;
    end
    return tagged Invalid; // no state kept/exported
  endmethod

  method ActionValue#(Maybe#(AddressWriterState)) snapshot();
  return tagged Invalid;
endmethod

  method Bool active() = activityWire;
endmodule

// ================== Dynamic Writer (pulse-gated, stride-aware) ==================
module mkAW_Dynamic#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,   // unused; kept for symmetry
    UInt#(7) shape_file, UInt#(7) tile_file
  )(ReconfigurableIOUnitChild_IFC#(AddressWriterConfig, AddressWriterState));

  Wire#(Bool) activityWire <- mkDWire(False);

  Reg#(Bool)       allocated        <- mkReg(False);
  Reg#(PortID)     data_in_idx      <- mkReg(0);   // tiles + stop-tokens
  Reg#(PortID)     pulse_in_idx     <- mkReg(0);   // pulse port (advance trigger)
  Reg#(StopToken)  cfg_rank         <- mkReg(0);   // expected rank (from cfg.common.rank)
  Reg#(UInt#(32))  base_addr        <- mkReg(0);
  Reg#(UInt#(32))  shape_multiplier <- mkReg(1);
  Reg#(Int#(32))   stride_cfg       <- mkReg(1);

  // tracking file position & logical indexing
  Reg#(UInt#(32))  lin_written  <- mkReg(0); // number of tiles (incl. pad) already written
  Reg#(UInt#(32))  pad_left     <- mkReg(0); // zeros to emit before first real tile
  Reg#(UInt#(32))  lin          <- mkReg(0); // current logical index (after pad)
  Reg#(UInt#(32))  sub_in_log   <- mkReg(0); // 0..shape_multiplier-1

  // shape inference via stop-tokens
  Reg#(UInt#(32))  rk_obs       <- mkReg(0);
  Vector#(MAX_RANK, Reg#(UInt#(32))) dimCnt <- replicateM(mkReg(0));
  Vector#(MAX_RANK, Reg#(UInt#(32))) dimLen <- replicateM(mkReg(0));
  Reg#(Bool)       shape_written <- mkReg(False);

  IOEncoder#(Bit#(256)) enc <- mkIOEncoder();

  Reg#(Bool) inited <- mkReg(False);

  function UInt#(32) i2u(Int#(32) x); return unpack(pack(x)); endfunction

  // Ensure stream/file position is contiguous: pad zeros up to target absolute 'addr'
  function Action padUpTo(UInt#(32) addr);
    return action
      while (lin_written < addr) begin
        enc.writeTile(tile_file, 0);
        lin_written <= lin_written + 1;
        activityWire <= True;
        $display("AW_DYNAMIC: gap pad @ addr=%0d", lin_written);
      end
    endaction;
  endfunction

  // stop-token–driven shape inference (same as AW_Linear)
  function Action handleStopToken(StopToken stTok);
    return action
      UInt#(32) uSt = zeroExtend(stTok);
      UInt#(32) rk_hint = zeroExtend(cfg_rank);
      UInt#(32) rk_next = (uSt > rk_obs) ? uSt : rk_obs;
      if (rk_hint > rk_next) rk_next = rk_hint;

      Vector#(MAX_RANK, UInt#(32)) c  = replicate(0);
      Vector#(MAX_RANK, UInt#(32)) dl = replicate(0);
      for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
        c[i]  = dimCnt[i];
        dl[i] = dimLen[i];
      end

      c[0] = c[0] + 1; // one logical tile along dim0

      for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
        if (uSt >= fromInteger(i+1)) begin
          UInt#(32) len_i = (c[i] == 0) ? 1 : c[i];
          dl[i] = len_i;
          c[i]  = 0;
          if (fromInteger(i+1) < valueOf(MAX_RANK)) c[i+1] = c[i+1] + 1;
        end
      end

      for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
        dimCnt[i] <= c[i];
        dimLen[i] <= dl[i];
      end
      rk_obs <= rk_next;

      // write final shape once the stream end is detected
      Bool stream_end = (cfg_rank != 0) && (uSt >= zeroExtend(cfg_rank));
      if (stream_end && !shape_written) begin
        Vector#(8, UInt#(32)) dimsW = replicate(0);
        for (Integer i=0; i<8; i=i+1) begin
          if (fromInteger(i) < cfg_rank) begin
            UInt#(32) v = (fromInteger(i) < valueOf(MAX_RANK)) ? dl[i] : 1;
            dimsW[i] = (v == 0) ? 1 : v;
          end
        end
        enc.writeShape(shape_file, zeroExtend(cfg_rank), dimsW);
        shape_written <= True;
        $display("AW_DYNAMIC: FINAL writeShape rank=%0d dims0=%0d dims1=%0d ...",
                cfg_rank, dimsW[0], dimsW[1]);
      end
    endaction;
  endfunction

  // --- init IO files once
  (* fire_when_enabled *)
  rule init (allocated && !inited);
    enc.init_shape(shape_file);
    enc.init_tiles(tile_file);
    inited <= True;
  endrule

  // --- global pad up to base_addr first
  (* fire_when_enabled *)
  rule padZeros (inited && allocated && pad_left > 0);
    enc.writeTile(tile_file, 0);
    pad_left   <= pad_left - 1;
    lin_written<= lin_written + 1;
    activityWire <= True;
    $display("AW_DYNAMIC: base pad @ addr=%0d (remain %0d)", lin_written-1, pad_left-1);
  endrule

  // --- pulse-gated run: need both pulse and a data tile; handles sub-tiles
  (* fire_when_enabled *)
  rule run (inited && allocated && (pad_left == 0)
            && ins[pulse_in_idx].notEmpty && ins[data_in_idx].notEmpty);
    Bool activity = False;

    // consume pulse only on a successful write (will deq below)
    let m = ins[data_in_idx].first;

    if (m.body matches tagged Tag_Data .d &&&
        tpl_1(d) matches tagged Tag_Tile .tile) begin

      // Absolute address = base + lin (logical)
      UInt#(32) addr = base_addr + lin;

      // Fill any skipped positions with zeros
      padUpTo(addr);

      // Now write the real tile
      enc.writeTile(tile_file, tile);
      lin_written <= addr + 1;
      activity = True;

      // consume inputs
      ins[data_in_idx].deq;
      ins[pulse_in_idx].deq;

      // shape inference only on the *last* sub-tile of a logical tile
      if (sub_in_log + 1 == shape_multiplier) begin
        handleStopToken(tpl_2(d));
      end

      // advance sub/lin according to stride
      let step = (stride_cfg <= 0) ? 1 : i2u(stride_cfg);
      if (sub_in_log + 1 == shape_multiplier) begin
        sub_in_log <= 0;
        lin        <= lin + step;
      end else begin
        sub_in_log <= sub_in_log + 1;
      end

      $display("AW_DYNAMIC: wrote @ abs=%0d lin=%0d sub=%0d/%0d",
               addr, lin, sub_in_log, shape_multiplier);
    end
    else begin
      // drop non-data safely
      ins[data_in_idx].deq;
      ins[pulse_in_idx].deq;
      activity = True;
    end

    activityWire <= activity;
  endrule

  method ActionValue#(Maybe#(AddressWriterState)) allocate(
      Tuple2#(Maybe#(AddressWriterConfig), Maybe#(AddressWriterState)) mcfg);
    if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AW_Dynamic) begin
      allocated        <= True;
      data_in_idx      <= cfg.common.input_idx;
      cfg_rank         <= cfg.common.rank;
      base_addr        <= cfg.common.base_addr;
      shape_multiplier <= case (cfg.mode_cfg) matches
                            tagged Tag_AW_Dyn .dcfg: dcfg.shape_multiplier;
                            default: 1;
                          endcase;

      // pulse port + stride from mode_cfg
      if (cfg.mode_cfg matches tagged Tag_AW_Dyn .dcfg) begin
        pulse_in_idx <= truncate(unpack(pack(dcfg.input_idx)));
        stride_cfg   <= dcfg.stride;
      end

      // reset counters
      lin_written   <= 0;
      pad_left      <= cfg.common.base_addr;
      lin           <= 0;
      sub_in_log    <= 0;

      // shape inference state
      rk_obs        <= 0;
      for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
        dimCnt[i] <= 0;
        dimLen[i] <= 0;
      end
      shape_written <= False;
      inited        <= False;
      $display("AW_DYNAMIC: allocate base=%0d mult=%0d stride=%0d data_in=%0d pulse_in=%0d",
               base_addr, shape_multiplier, stride_cfg, data_in_idx, pulse_in_idx);
    end else begin
      allocated <= False;
    end
    return tagged Invalid;
  endmethod

  method ActionValue#(Maybe#(AddressWriterState)) snapshot();
  return tagged Invalid;
endmethod

  method Bool active() = activityWire;
endmodule


// ================== Random Writer (addr-driven: one request -> one sub-tile) ==================
module mkAW_Random#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,   // unused; kept for symmetry
    UInt#(7) shape_file, UInt#(7) tile_file
  )(ReconfigurableIOUnitChild_IFC#(AddressWriterConfig, AddressWriterState));

  Wire#(Bool) activityWire <- mkDWire(False);

  Reg#(Bool)       allocated        <- mkReg(False);
  Reg#(PortID)     data_in_idx      <- mkReg(0);  // tiles + stop-tokens
  Reg#(PortID)     addr_in_idx      <- mkReg(0);  // logical index requests
  Reg#(StopToken)  cfg_rank         <- mkReg(0);
  Reg#(UInt#(32))  base_addr        <- mkReg(0);
  Reg#(UInt#(32))  shape_multiplier <- mkReg(1);

  // track file position and subtile counting (request-per-subtile)
  Reg#(UInt#(32))  lin_written  <- mkReg(0);
  Reg#(UInt#(32))  pad_left     <- mkReg(0);
  Reg#(UInt#(32))  sub_in_log   <- mkReg(0);

  // shape inference via stop-tokens
  Reg#(UInt#(32))  rk_obs       <- mkReg(0);
  Vector#(MAX_RANK, Reg#(UInt#(32))) dimCnt <- replicateM(mkReg(0));
  Vector#(MAX_RANK, Reg#(UInt#(32))) dimLen <- replicateM(mkReg(0));
  Reg#(Bool)       shape_written <- mkReg(False);

  IOEncoder#(Bit#(256)) enc <- mkIOEncoder();
  Reg#(Bool) inited <- mkReg(False);

  // Ensure stream/file position is contiguous: pad zeros up to target absolute 'addr'
  function Action padUpTo(UInt#(32) addr);
    return action
      while (lin_written < addr) begin
        enc.writeTile(tile_file, 0);
        lin_written <= lin_written + 1;
        activityWire <= True;
        $display("AW_RANDOM: gap pad @ addr=%0d", lin_written);
      end
    endaction;
  endfunction

  // stop-token–driven shape inference (same as AW_Linear)
  function Action handleStopToken(StopToken stTok);
    return action
      UInt#(32) uSt = zeroExtend(stTok);
      UInt#(32) rk_hint = zeroExtend(cfg_rank);
      UInt#(32) rk_next = (uSt > rk_obs) ? uSt : rk_obs;
      if (rk_hint > rk_next) rk_next = rk_hint;

      Vector#(MAX_RANK, UInt#(32)) c  = replicate(0);
      Vector#(MAX_RANK, UInt#(32)) dl = replicate(0);
      for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
        c[i]  = dimCnt[i];
        dl[i] = dimLen[i];
      end

      c[0] = c[0] + 1; // one logical tile along dim0

      for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
        if (uSt >= fromInteger(i+1)) begin
          UInt#(32) len_i = (c[i] == 0) ? 1 : c[i];
          dl[i] = len_i;
          c[i]  = 0;
          if (fromInteger(i+1) < valueOf(MAX_RANK)) c[i+1] = c[i+1] + 1;
        end
      end

      for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
        dimCnt[i] <= c[i];
        dimLen[i] <= dl[i];
      end
      rk_obs <= rk_next;

      Bool stream_end = (cfg_rank != 0) && (uSt >= zeroExtend(cfg_rank));
      if (stream_end && !shape_written) begin
        Vector#(8, UInt#(32)) dimsW = replicate(0);
        for (Integer i=0; i<8; i=i+1) begin
          if (fromInteger(i) < cfg_rank) begin
            UInt#(32) v = (fromInteger(i) < valueOf(MAX_RANK)) ? dl[i] : 1;
            dimsW[i] = (v == 0) ? 1 : v;
          end
        end
        enc.writeShape(shape_file, zeroExtend(cfg_rank), dimsW);
        shape_written <= True;
        $display("AW_RANDOM: FINAL writeShape rank=%0d dims0=%0d dims1=%0d ...",
                cfg_rank, dimsW[0], dimsW[1]);
      end
    endaction;
  endfunction

  // --- init IO files once
  (* fire_when_enabled *)
  rule init (allocated && !inited);
    enc.init_shape(shape_file);
    enc.init_tiles(tile_file);
    inited <= True;
  endrule

  // --- base padding
  (* fire_when_enabled *)
  rule padZeros (inited && allocated && pad_left > 0);
    enc.writeTile(tile_file, 0);
    pad_left    <= pad_left - 1;
    lin_written <= lin_written + 1;
    activityWire <= True;
    $display("AW_RANDOM: base pad @ addr=%0d (remain %0d)", lin_written-1, pad_left-1);
  endrule

  // --- one address request + one data tile -> write one sub-tile at base + addr
  (* fire_when_enabled *)
  rule run (inited && allocated && (pad_left == 0)
            && ins[addr_in_idx].notEmpty && ins[data_in_idx].notEmpty);
    Bool activity = False;

    let req = ins[addr_in_idx].first;
    UInt#(32) lin = truncate(unpack(pack(req))); // interpret low 32b as logical index
    let m = ins[data_in_idx].first;

    if (m.body matches tagged Tag_Data .d &&&
        tpl_1(d) matches tagged Tag_Tile .tile) begin

      UInt#(32) addr = base_addr + lin;

      // fill gaps if any
      padUpTo(addr);

      // write the tile
      enc.writeTile(tile_file, tile);
      lin_written <= addr + 1;
      activity = True;

      // consume inputs
      ins[addr_in_idx].deq;
      ins[data_in_idx].deq;

      // shape inference only on last sub-tile of a logical tile
      if (sub_in_log + 1 == shape_multiplier) begin
        handleStopToken(tpl_2(d));
        sub_in_log <= 0;
      end else begin
        sub_in_log <= sub_in_log + 1;
      end

      $display("AW_RANDOM: wrote @ abs=%0d lin=%0d sub=%0d/%0d",
               addr, lin, sub_in_log, shape_multiplier);
    end
    else begin
      // drop non-data safely
      ins[data_in_idx].deq;
      ins[addr_in_idx].deq;
      activity = True;
    end

    activityWire <= activity;
  endrule

  method ActionValue#(Maybe#(AddressWriterState)) allocate(
      Tuple2#(Maybe#(AddressWriterConfig), Maybe#(AddressWriterState)) mcfg);
    if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AW_Random) begin
      allocated        <= True;
      data_in_idx      <= cfg.common.input_idx; // tile stream
      cfg_rank         <= cfg.common.rank;
      base_addr        <= cfg.common.base_addr;

      if (cfg.mode_cfg matches tagged Tag_AW_Rand .rcfg) begin
        addr_in_idx      <= truncate(unpack(pack(rcfg.input_idx))); // request port
        shape_multiplier <= rcfg.shape_multiplier;
      end else begin
        addr_in_idx      <= 0;
        shape_multiplier <= 1;
      end

      // reset counters
      lin_written   <= 0;
      pad_left      <= cfg.common.base_addr;
      sub_in_log    <= 0;

      // shape inference state
      rk_obs        <= 0;
      for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
        dimCnt[i] <= 0;
        dimLen[i] <= 0;
      end
      shape_written <= False;
      inited        <= False;

      $display("AW_RANDOM: allocate base=%0d mult=%0d data_in=%0d addr_in=%0d",
               base_addr, shape_multiplier, data_in_idx, addr_in_idx);
    end else begin
      allocated <= False;
    end
    return tagged Invalid;
  endmethod

  method ActionValue#(Maybe#(AddressWriterState)) snapshot();
  return tagged Invalid;
endmethod

  method Bool active() = activityWire;
endmodule

// // ================== SelectGen child (stub) ==================
module mkSelectGen#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,    // unused
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,
    UInt#(7) select_file                                 // use shape_file slot as selector file id
  )(ReconfigurableIOUnitChild_IFC#(SelectGenConfig, SelectGenState));

  Wire#(Bool) activityWire <- mkDWire(False);

  // cfg/state
  Reg#(Bool)       allocated   <- mkReg(False);
  Reg#(PortID)     output_idx  <- mkReg(0);
  Reg#(UInt#(32))  cfg_rank    <- mkReg(0);
  Reg#(PortID)     target_pid  <- mkReg(0);

  // simple lifecycle
  Reg#(Bool) opened  <- mkReg(False);
  Reg#(Bool) emitted <- mkReg(False);

  // optional: a tiny counter for snapshot()
  Reg#(UInt#(32)) dbg_cnt <- mkReg(0);

  let out = outs[output_idx];

  // file-backed selector reader
  SelectGenReader r <- mkSelectGenReader(select_file);

  // open once when allocated
  (* fire_when_enabled *)
  rule doOpen (!opened && allocated);
    r.open("");
    opened <= True;
  endrule

  // read once, emit once
  (* fire_when_enabled *)
  rule run (opened && allocated && !emitted);
    Bool activity = False;

    let m <- r.read();
    if (m matches tagged Valid .sel128) begin
      Bit#(256) tile = zeroExtend(pack(sel128));        // pad 128b -> 256b
      StopToken st   = truncate(cfg_rank);              // mark end-of-stream at rank

      out.enq(ChannelMessage {
        body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st)
      });

      emitted  <= True;
      dbg_cnt  <= dbg_cnt + 1;
      activity = True;
      $display("SELECTGEN: emitted selector (128b->256b) with st=%0d", st);
    end

    activityWire <= activity;
  endrule

  // ------- IFace -------
  method ActionValue#(Maybe#(SelectGenState)) allocate(
      Tuple2#(Maybe#(SelectGenConfig), Maybe#(SelectGenState)) mcfg);
    // no previous state to return
    Maybe#(SelectGenState) prev = tagged Invalid;

    if (tpl_1(mcfg) matches tagged Valid .cfg) begin
      allocated  <= True;
      output_idx <= unpack(pack(truncate(cfg.output_idx)));
      cfg_rank   <= cfg.rank;
      target_pid <= cfg.target_pid;          // not used in this simple version

      opened  <= False;                      // force re-open
      emitted <= False;                      // emit again on re-allocate
      dbg_cnt <= 0;
    end else begin
      allocated <= False;
    end

    return prev;
  endmethod

  method ActionValue#(Maybe#(SelectGenState)) snapshot();
    return tagged Valid SelectGenState{ debug_counter: dbg_cnt };
  endmethod

  method Bool active() = activityWire || (allocated && !emitted);
endmodule

// ================== Reader parent ==================
interface ARParent_IFC;
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(Tuple2#(Maybe#(AddressReaderConfig), Maybe#(AddressReaderState)) cfg);
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) snapshot();
    method Bool active();
endinterface

module mkAddressReader#( Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins
                    , Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, 
                    UInt#(7) shape_file, UInt#(7) tile_file
                    )(ARParent_IFC);

let ar_lin <- mkAR_Linear(ins, shape_file, tile_file);
let ar_dyn <- mkAR_Dynamic(ins, outs, shape_file, tile_file);
let ar_rnd <- mkAR_Random(ins, outs, shape_file, tile_file);

Reg#(Bit#(3)) owner <- mkReg(0); // 1=lin, 2=dyn, 4=rnd

method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(Tuple2#(Maybe#(AddressReaderConfig), Maybe#(AddressReaderState)) mcfg);
    Maybe#(AddressReaderState) old = tagged Invalid;
    if (tpl_1(mcfg) matches tagged Valid .cfg) begin
    case (cfg.mode)
        AR_Linear:  begin old <- ar_lin.allocate(mcfg); owner <= 1; end
        AR_Dynamic: begin old <- ar_dyn.allocate(mcfg); owner <= 2; end
        AR_Random:  begin old <- ar_rnd.allocate(mcfg); owner <= 4; end
    endcase
    end
    Maybe#(ReconfigurableIOUnitState) s = tagged Invalid;
    if (old matches tagged Valid .s) s = tagged Valid (tagged Tag_AR s);
    return s;
endmethod

method ActionValue#(Maybe#(ReconfigurableIOUnitState)) snapshot();
    Maybe#(ReconfigurableIOUnitState) st = tagged Invalid;
    case (owner)
    1: begin let s <- ar_lin.snapshot();
            if (s matches tagged Valid .x) st = tagged Valid (tagged Tag_AR x);
        end
    2: begin let s <- ar_dyn.snapshot();
            if (s matches tagged Valid .x) st = tagged Valid (tagged Tag_AR x);
        end
    4: begin let s <- ar_rnd.snapshot();
            if (s matches tagged Valid .x) st = tagged Valid (tagged Tag_AR x);
        end
    default: st = tagged Invalid;
    endcase
    return st;
endmethod

method Bool active() = ar_lin.active() || ar_dyn.active() || ar_rnd.active();
endmodule

// ================== Writer parent ==================
interface AWParent_IFC;
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(Tuple2#(Maybe#(AddressWriterConfig), Maybe#(AddressWriterState)) cfg);
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) snapshot();
    method Bool active();
endinterface

module mkAddressWriter#( Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins
                    , Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, 
                    UInt#(7) shape_file, UInt#(7) tile_file
                    )(AWParent_IFC);

let aw_lin <- mkAW_Linear(ins, outs, shape_file, tile_file);
let aw_dyn <- mkAW_Dynamic(ins, outs, shape_file, tile_file);
let aw_rnd <- mkAW_Random(ins, outs, shape_file, tile_file);

Reg#(Bit#(3)) owner <- mkReg(0); // 1=lin, 2=dyn, 4=rnd

method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(Tuple2#(Maybe#(AddressWriterConfig), Maybe#(AddressWriterState)) mcfg);
    Maybe#(AddressWriterState) old = tagged Invalid;
    if (tpl_1(mcfg) matches tagged Valid .cfg) begin
    case (cfg.mode)
        AW_Linear:  begin old <- aw_lin.allocate(mcfg); owner <= 1; end
        AW_Dynamic: begin old <- aw_dyn.allocate(mcfg); owner <= 2; end
        AW_Random:  begin old <- aw_rnd.allocate(mcfg); owner <= 4; end
    endcase
    end
    Maybe#(ReconfigurableIOUnitState) s = tagged Invalid;
    if (old matches tagged Valid .s) s = tagged Valid (tagged Tag_AW s);
    return s;
endmethod

method ActionValue#(Maybe#(ReconfigurableIOUnitState)) snapshot();
    Maybe#(ReconfigurableIOUnitState) st = tagged Invalid;
    case (owner)
    1: begin let s <- aw_lin.snapshot();
            if (s matches tagged Valid .x) st = tagged Valid (tagged Tag_AW x);
        end
    2: begin let s <- aw_dyn.snapshot();
            if (s matches tagged Valid .x) st = tagged Valid (tagged Tag_AW x);
        end
    4: begin let s <- aw_rnd.snapshot();
            if (s matches tagged Valid .x) st = tagged Valid (tagged Tag_AW x);
        end
    default: st = tagged Invalid;
    endcase
    return st;
endmethod

method Bool active() = aw_lin.active() || aw_dyn.active() || aw_rnd.active();
endmodule

// ================== Top-level wrapper ==================
interface ReconfigurableIOUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) configure(ReconfigurableIOUnitSnapshot snap);
    method Bool active();
endinterface

module mkReconfigurableIOUnit#(
Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) inputs,
Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outputs,
Bit#(4) id, 
UInt#(7) shape_file, UInt#(7) tile_file
) (ReconfigurableIOUnit_IFC);

let ar_parent <- mkAddressReader(inputs, outputs, shape_file, tile_file);
let aw_parent <- mkAddressWriter(inputs, outputs, shape_file, tile_file);
let sg        <- mkSelectGen(inputs, outputs, shape_file);

method ActionValue#(Maybe#(ReconfigurableIOUnitState)) configure(ReconfigurableIOUnitSnapshot s);
    let mcfg = tpl_1(s);
    let output_state = tagged Invalid;
    if (mcfg matches tagged Valid .cfg) begin
    case (cfg) matches
        tagged Tag_AR .ar: output_state <- ar_parent.allocate(tuple2(tagged Valid ar, tagged Invalid));
        tagged Tag_AW .aw: output_state <- aw_parent.allocate(tuple2(tagged Valid aw, tagged Invalid));
        tagged Tag_SG .sgc: begin
            let old <- sg.allocate(tuple2(tagged Valid sgc, tagged Invalid));
            if (old matches tagged Valid .st) begin
                ReconfigurableIOUnitState sg_state = tagged Tag_SG st;
                output_state = tagged Valid sg_state;
            end else begin
                output_state = tagged Invalid;
            end
        end
    endcase
    end
    return output_state;
endmethod

method Bool active();
    return ar_parent.active() || aw_parent.active() || sg.active();
    // return ar_parent.active() || aw_parent.active();
endmethod

endmodule

module mkLinearReaderTest(Empty);

  // Outputs from reader
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  // DUT
  let reader <- mkAR_Linear(outs, 0, 1);

  // Helper to build a linear config quickly
  function AddressReaderConfig mkCfg(UInt#(32) out_idx, UInt#(32) rankVal, UInt#(32) mult, UInt#(32) base);
    return AddressReaderConfig{
      mode: AR_Linear,
      common: AddressReaderCommon{
        output_idx: fromInteger(0) + truncate(out_idx),
        rank:       truncate(rankVal),
        shape_multiplier: mult,
        base_addr:  base
      },
      mode_cfg: tagged Tag_AR_Linear AR_LinearCfg{}
    };
  endfunction

  function AddressReaderState mkState(UInt#(32) logical_left);
    return AddressReaderState {
      logical_left: logical_left
    };
  endfunction

  // Drain & print one message if present
  function Action drainOne(FIFOF#(ChannelMessage) q, Integer port);
    return action
      if (q.notEmpty) begin
        let m = q.first;
        $display("[OUT %0d] %s", port, fshow(m));
        q.deq;
      end
    endaction;
  endfunction

  Reg#(UInt#(32)) cycles <- mkReg(0);

  mkAutoFSM(
    seq
      action
        let _ <- reader.allocate(tuple2(tagged Valid mkCfg(0, 0, 1, 0), tagged Valid mkState(0))); // last two are shape and data file IDsp
      endaction

      // 3) run a few hundred cycles, drain prints if data arrives
      while (cycles < 512) seq
        action
          for (Integer p = 0; p < valueOf(NUM_OUTPUTS); p=p+1) drainOne(outs[p], p);
          cycles <= cycles + 1;
        endaction
      endseq

      action $finish(0); endaction
    endseq
  );

endmodule

module mkDynamicReaderTest(Empty);

  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  let reader <- mkAR_Dynamic(ins, outs, 0, 1);

  function AddressReaderConfig mkDynCfg(UInt#(32) out_idx, UInt#(32) rankVal, UInt#(32) mult, UInt#(32) base, UInt#(32) in_idx, Int#(32) stride);
    return AddressReaderConfig{
      mode: AR_Dynamic,
      common: AddressReaderCommon{
        output_idx: fromInteger(0) + truncate(out_idx),
        rank:       truncate(rankVal),
        shape_multiplier: mult,
        base_addr:  base
      },
      mode_cfg: tagged Tag_AR_Dyn AR_DynCfg{
        stride:     stride,
        input_idx:  unpack(truncate(pack(in_idx))) // Int#(32) from UInt
      }
    };
  endfunction

  function AddressReaderState mkState(UInt#(32) logical_left);
    return AddressReaderState{ logical_left: logical_left };
  endfunction

  // Treat an all-zero message as a pulse (payload ignored by mkAR_Dynamic)
  function ChannelMessage mkPulseMsg(); return unpack(0); endfunction

  function Action drainOne(FIFOF#(ChannelMessage) q, Integer port);
    return action
      if (q.notEmpty) begin
        let m = q.first; q.deq;
        $display("[OUT %0d] %s", port, fshow(m));
      end
    endaction;
  endfunction

  Reg#(UInt#(32)) cycles      <- mkReg(0);
  Reg#(UInt#(32)) pulses_sent <- mkReg(0);
  let pulse_port = 0;

  mkAutoFSM(
    seq
      // Configure: out=0, rank from file, mult=1, base=0, pulse input port=0
      action
        let _ <- reader.allocate(tuple2(tagged Valid mkDynCfg(0, 0, 1, 1, fromInteger(pulse_port), 2),
                                        tagged Valid mkState(0)));
      endaction

      // Run: emit a pulse every 3 cycles; drain outputs every cycle
      while (cycles < 512) seq
        action
          if (cycles % 15 == 1 && ins[pulse_port].notFull) begin
            ins[pulse_port].enq(mkPulseMsg());
            pulses_sent <= pulses_sent + 1;
            $display("[IN  %0d] pulse %0d", pulse_port, pulses_sent + 1);
          end
          for (Integer p = 0; p < valueOf(NUM_OUTPUTS); p=p+1) drainOne(outs[p], p);
          cycles <= cycles + 1;
        endaction
      endseq

      action $finish(0); endaction
    endseq
  );

endmodule

module mkRandomReaderTest(Empty);

  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  let reader <- mkAR_Random(ins, outs, 0, 1);

  function AddressReaderConfig mkRandCfg(UInt#(32) out_idx, UInt#(32) rankVal, UInt#(32) mult, UInt#(32) base, UInt#(32) in_idx);
    return AddressReaderConfig{
      mode: AR_Random,
      common: AddressReaderCommon{
        output_idx: fromInteger(0) + truncate(out_idx),
        rank:       truncate(rankVal),
        shape_multiplier: mult,
        base_addr:  base
      },
      mode_cfg: tagged Tag_AR_Rand AR_RandCfg{
        input_idx:  unpack(truncate(pack(in_idx))) // Int#(32) from UInt
      }
    };
  endfunction

  function ChannelMessage mkAddrMsg(UInt#(32) a);
    return unpack(zeroExtend(pack(a)));  // encode address in low bits
  endfunction

  function Action drainOne(FIFOF#(ChannelMessage) q, Integer port);
    return action
      if (q.notEmpty) begin
        let m = q.first; q.deq;
        $display("[OUT %0d] %s", port, fshow(m));
      end
    endaction;
  endfunction

  // pseudo-random request stream over 0..5 (works with a 2x3 dataset)
  function UInt#(32) reqGen(UInt#(32) n); return (n * 5 + 1) % 6; endfunction

  Reg#(UInt#(32)) cycles      <- mkReg(0);
  Reg#(UInt#(32)) reqs_sent   <- mkReg(0);
  let req_port = 0;

  mkAutoFSM(
    seq
      // Configure: out=0, rank from file, mult=1, base=0, request input=0
      action
        let _ <- reader.allocate(tuple2(tagged Valid mkRandCfg(0, 0, 1, 0, fromInteger(req_port)),
                                        tagged Invalid));
      endaction

      // Issue an address request every 7 cycles
      while (cycles < 512) seq
        action
          if (cycles % 7 == 1 && ins[req_port].notFull) begin
            let addr = reqGen(reqs_sent);
            ins[req_port].enq(mkAddrMsg(addr));
            reqs_sent <= reqs_sent + 1;
            $display("[IN  %0d] addr %0d (req %0d)", req_port, addr, reqs_sent + 1);
          end

          for (Integer p = 0; p < valueOf(NUM_OUTPUTS); p=p+1) drainOne(outs[p], p);
          cycles <= cycles + 1;
        endaction
      endseq

      action $finish(0); endaction
    endseq
  );
endmodule

module mkLinearWriterTest(Empty);

  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  let writer <- mkAW_Linear(ins, outs, 0, 1);

  // AW config helper
  function AddressWriterConfig mkWCfg(UInt#(32) in_idx, UInt#(32) rankVal, UInt#(32) mult, UInt#(32) base);
    return AddressWriterConfig{
      mode: AW_Linear,
      common: AddressWriterCommon{
        input_idx:  truncate(in_idx),
        output_idx: 0,                 // unused
        rank:       truncate(rankVal),
        base_addr:  base
      },
      mode_cfg: tagged Tag_AW_Linear AW_LinearCfg{
        shape_multiplier: mult,
        base_addr:        base       // ignored by writer (uses common.base_addr)
      }
    };
  endfunction

  // Build a data message with a 256-bit tile (stoptoken ignored by writer)
  function ChannelMessage mkMsg(Bit#(256) t, StopToken st);
    return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
  endfunction

  // sample tiles
  Bit#(256) t0 = 256'hccc3456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
  Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

  Reg#(UInt#(32)) cycles <- mkReg(0);
  Reg#(UInt#(32)) sent   <- mkReg(0);

  mkAutoFSM(
    seq
      // Configure writer: input=0, mult=1, base_addr=3 (pads three zeros first)
      action
          let _ <- writer.allocate(tuple2(tagged Valid mkWCfg(0, 3, 1, 3), tagged Invalid));
      endaction

      // Feed 6 tiles, one every 5 cycles
      while (cycles < 200) seq
        action
          if (cycles % 5 == 1 && sent < 6) begin
            case (sent)
              0: ins[0].enq(mkMsg(t0, 0));
              1: ins[0].enq(mkMsg(t1, 1));
              2: ins[0].enq(mkMsg(t2, 0));
              3: ins[0].enq(mkMsg(t3, 1));
              4: ins[0].enq(mkMsg(t4, 0));
              5: ins[0].enq(mkMsg(t5, 3));
            endcase
            sent <= sent + 1;
            $display("[IN ] enq tile %0d", sent);
          end
          cycles <= cycles + 1;
        endaction
      endseq

      action $finish(0); endaction
    endseq
  );
endmodule

// ================== Dynamic Writer Test ==================
module mkDynamicWriterTest(Empty);

  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  // Use separate files (ids) from other tests to avoid clobbering
  let writer <- mkAW_Dynamic(ins, outs, 2, 3);

  function AddressWriterConfig mkDynWCfg(UInt#(32) data_in_idx
                                       , UInt#(32) rankVal
                                       , UInt#(32) mult
                                       , UInt#(32) base
                                       , UInt#(32) pulse_in_idx
                                       , Int#(32)  stride);
    return AddressWriterConfig{
      mode: AW_Dynamic,
      common: AddressWriterCommon{
        input_idx:  truncate(data_in_idx),
        output_idx: 0,
        rank:       truncate(rankVal),
        base_addr:  base
      },
      mode_cfg: tagged Tag_AW_Dyn AW_DynCfg{
        shape_multiplier: mult,
        base_addr:        base,     // writer ignores; uses common.base_addr
        stride:           stride,
        input_idx:        unpack(truncate(pack(pulse_in_idx)))
      }
    };
  endfunction

  function ChannelMessage mkMsg(Bit#(256) t, StopToken st);
    return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
  endfunction
  function ChannelMessage mkPulse(); return unpack(0); endfunction

  // sample tiles + stop tokens (same pattern as linear writer test)
  Bit#(256) t0 = 256'hccc3456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
  Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

  Reg#(UInt#(32)) cycles <- mkReg(0);
  Reg#(UInt#(32)) sent   <- mkReg(0);

  let data  = 0;  // data tiles port
  let pulse = 1;  // pulses port

  mkAutoFSM(
    seq
      // Configure: data_in=0, rank=3, mult=1, base=2 (pads two zeros first), pulse_in=1, stride=1
      action
        let _ <- writer.allocate(tuple2(tagged Valid mkDynWCfg(fromInteger(data), 3, 1, 2, fromInteger(pulse), 1),
                                        tagged Invalid));
      endaction

      // Drive: every 5 cycles enqueue (pulse + data) if space; send 6 tiles
      while (cycles < 300) seq
        action
          if (cycles % 5 == 1 && sent < 6) begin
            // pulse
            ins[pulse].enq(mkPulse());

            // data (tile + stop token)
            case (sent)
              0: ins[data].enq(mkMsg(t0, 0));
              1: ins[data].enq(mkMsg(t1, 1));
              2: ins[data].enq(mkMsg(t2, 0));
              3: ins[data].enq(mkMsg(t3, 1));
              4: ins[data].enq(mkMsg(t4, 0));
              5: ins[data].enq(mkMsg(t5, 3)); // closes dims up to rank
            endcase

            $display("[DW] enq pulse+tile %0d", sent);
            sent <= sent + 1;
          end
          cycles <= cycles + 1;
        endaction
      endseq

      action $finish(0); endaction
    endseq
  );
endmodule


// ================== Random Writer Test ==================
module mkRandomWriterTest(Empty);

  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  // Separate files (ids)
  let writer <- mkAW_Random(ins, outs, 4, 5);

  function AddressWriterConfig mkRandWCfg(UInt#(32) data_in_idx
                                         , UInt#(32) rankVal
                                         , UInt#(32) mult
                                         , UInt#(32) base
                                         , UInt#(32) addr_in_idx);
    return AddressWriterConfig{
      mode: AW_Random,
      common: AddressWriterCommon{
        input_idx:  truncate(data_in_idx), // data tiles
        output_idx: 0,
        rank:       truncate(rankVal),
        base_addr:  base
      },
      mode_cfg: tagged Tag_AW_Rand AW_RandCfg{
        shape_multiplier: mult,
        base_addr:        base, // ignored by writer
        input_idx:        unpack(truncate(pack(addr_in_idx))) // address port
      }
    };
  endfunction

  function ChannelMessage mkMsg(Bit#(256) t, StopToken st);
    return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
  endfunction
  function ChannelMessage mkAddr(UInt#(32) a); return unpack(zeroExtend(pack(a))); endfunction

  // tiles + stop tokens (same as above)
  Bit#(256) t0 = 256'hccc3456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
  Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

  Reg#(UInt#(32)) cycles <- mkReg(0);
  Reg#(UInt#(32)) sent   <- mkReg(0);

  let data = 0;  // tiles
  let addr = 1;  // logical indices

  mkAutoFSM(
    seq
      // Configure: data_in=0, rank=3, mult=1, base=1 (pads one zero), addr_in=1
      action
        let _ <- writer.allocate(tuple2(tagged Valid mkRandWCfg(fromInteger(data), 3, 1, 1, fromInteger(addr)),
                                        tagged Invalid));
      endaction

      // Issue (address + matching data) every 6 cycles; addresses 0..5 in order
      while (cycles < 300) seq
        action
          if (cycles % 6 == 1 && sent < 6) begin
            // address
            ins[addr].enq(mkAddr(sent));

            // data aligned with requested logical index (stop tokens define logical boundaries)
            case (sent)
              0: ins[data].enq(mkMsg(t0, 0));
              1: ins[data].enq(mkMsg(t1, 1));
              2: ins[data].enq(mkMsg(t2, 0));
              3: ins[data].enq(mkMsg(t3, 1));
              4: ins[data].enq(mkMsg(t4, 0));
              5: ins[data].enq(mkMsg(t5, 3));
            endcase

            $display("[RW] enq addr=%0d + tile %0d", sent, sent);
            sent <= sent + 1;
          end
          cycles <= cycles + 1;
        endaction
      endseq

      action $finish(0); endaction
    endseq
  );
endmodule

module mkSelectGenTest(Empty);
  // Ports
  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  // File id to use for selector
  UInt#(7) sel_file = 6;

  // 128-bit selector to write/read
  UInt#(128) selector = 128'hDEADBEEFCAFEBABE0123456789ABCDEF;

  // Encoder to create the file
  SelectGenEncoder#(Bit#(256)) enc <- mkSelectGenEncoder();

  // DUT
  let sg <- mkSelectGen(ins, outs, sel_file);

  function Action drainOne(FIFOF#(ChannelMessage) q, Integer port, Reg#(Bool) done);
    return action
      if (q.notEmpty) begin
        let m = q.first; q.deq;
        $display("[SG OUT %0d] %s", port, fshow(m));
        done <= True;
      end
    endaction;
  endfunction

  // Helper: build config
  function SelectGenConfig mkSGCfg(UInt#(32) out_idx, UInt#(32) rankVal, UInt#(32) tgt_pid);
    return SelectGenConfig{
      input_idx: 0,                          // unused
      output_idx: unpack(pack(truncate(out_idx))), 
      rank:       rankVal,
      target_pid: truncate(tgt_pid)          // unused in simple version
    };
  endfunction

  Reg#(Bool) done   <- mkReg(False);
  Reg#(UInt#(32)) t <- mkReg(0);

  mkAutoFSM(
    seq
      // 1) Create selector file
      enc.init(sel_file);
      enc.write(sel_file, selector);
      enc.close();

      // 2) Configure SelectGen to emit one tile to outs[0] with rank=2
      action
        let _ <- sg.allocate(tuple2(tagged Valid mkSGCfg(0, 2, 0), tagged Invalid));
      endaction

      // 3) Drain exactly one output message
      while (!done && t < 128) seq
        action
          drainOne(outs[0], 0, done);
          t <= t + 1;
        endaction
      endseq

      action
        if (!done) $display("ERROR: SelectGen did not emit within %0d cycles", t);
        $finish(0);
      endaction
    endseq
  );
endmodule

module mkIOUnitSmokeTest(Empty);

  // Fabric
  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage))  ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage))  outs <- replicateM(mkFIFOF);

  // Files: assume 0/1 exist for AR (shape/tiles). SelectGen uses file 6.
  let iou <- mkReconfigurableIOUnit(ins, outs, 0, 0, 1);

  // For SelectGen file creation
  SelectGenEncoder#(Bit#(256)) sgen <- mkSelectGenEncoder();
  UInt#(7) sel_file = 6;
  UInt#(128) selector = 128'hFEEDFACE_CAFEBABE_01234567_89ABCDEF;

  // Helpers ---------------------------------------------------------
  function Action drainAll();
    return action
      for (Integer p=0; p<valueOf(NUM_OUTPUTS); p=p+1) begin
        if (outs[p].notEmpty) begin
          let m = outs[p].first; outs[p].deq;
          $display("[OUT %0d] %s", p, fshow(m));
        end
      end
    endaction;
  endfunction

  // Build snapshots for configure()
  function ReconfigurableIOUnitSnapshot snapAR(AddressReaderConfig c);
    return tuple2(tagged Valid (tagged Tag_AR c), tagged Invalid);
  endfunction
  function ReconfigurableIOUnitSnapshot snapAW(AddressWriterConfig c);
    return tuple2(tagged Valid (tagged Tag_AW c), tagged Invalid);
  endfunction
  function ReconfigurableIOUnitSnapshot snapSG(SelectGenConfig c);
    return tuple2(tagged Valid (tagged Tag_SG c), tagged Invalid);
  endfunction

  // Quick cfg builders
  function AddressReaderConfig mkCfgAR(UInt#(32) out_idx, UInt#(32) base);
    return AddressReaderConfig{
      mode: AR_Linear,
      common: AddressReaderCommon{
        output_idx: truncate(out_idx), rank: 0, shape_multiplier: 1, base_addr: base
      },
      mode_cfg: tagged Tag_AR_Linear AR_LinearCfg{}
    };
  endfunction

  function AddressWriterConfig mkCfgAW_L(UInt#(32) in_idx, UInt#(32) base, UInt#(32) rankVal);
    return AddressWriterConfig{
      mode: AW_Linear,
      common: AddressWriterCommon{
        input_idx: truncate(in_idx), output_idx: 0, base_addr: base, rank: truncate(rankVal)
      },
      mode_cfg: tagged Tag_AW_Linear AW_LinearCfg{ shape_multiplier: 1, base_addr: base }
    };
  endfunction

  function SelectGenConfig mkCfgSG(UInt#(32) out_idx, UInt#(32) rankVal);
    return SelectGenConfig{
      input_idx: 0, output_idx: unpack(pack(truncate(out_idx))), rank: rankVal, target_pid: 0
    };
  endfunction

  // Data builder
  function ChannelMessage mkTile(Bit#(256) t, StopToken st);
    return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
  endfunction

  // Tiles for AW
  Bit#(256) t0 = 256'hccc3456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef; // replace ... with your preferred pattern
  Bit#(256) t1 = 256'h8883456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef;

  Reg#(UInt#(32)) cyc <- mkReg(0);
  Reg#(UInt#(32)) phase <- mkReg(0);

  mkAutoFSM(seq
    // --- Phase 0: prepare SelectGen file ---
    sgen.init(sel_file);
    sgen.write(sel_file, selector);
    sgen.close();

    // --- Phase 1: SelectGen via IOUnit.configure ---
    action
      let _ <- iou.configure(snapSG(mkCfgSG(0, 2)));
      $display("[CFG] SelectGen configured");
    endaction

    // Run some cycles to emit SG tile
    while (cyc < 64) seq
      action
        drainAll();
        cyc <= cyc + 1;
      endaction
    endseq
    action cyc <= 0; endaction

    // --- Phase 2: AW_Linear via IOUnit.configure; feed two tiles on ins[0] ---
    action
      let _ <- iou.configure(snapAW(mkCfgAW_L(0, 3 /*pad 3 zeros*/, 3 /*rank hint*/)));
      $display("[CFG] AW_Linear configured");
    endaction
    // Feed tiles every 4 cycles
    while (cyc < 40) seq
      action
        if (cyc == 5 && ins[0].notFull) ins[0].enq(mkTile(t0, 1)); // st=1
        if (cyc == 9 && ins[0].notFull) ins[0].enq(mkTile(t1, 3)); // st=3 -> stream end
        drainAll();
        cyc <= cyc + 1;
      endaction
    endseq
    action cyc <= 0; endaction

    // --- Phase 3: AR_Linear via IOUnit.configure (reads from files 0/1) ---
    action
      let _ <- iou.configure(snapAR(mkCfgAR(0, 0)));
      $display("[CFG] AR_Linear configured");
    endaction
    while (cyc < 256) seq
      action
        drainAll();
        cyc <= cyc + 1;
      endaction
    endseq

    $display("[DONE] IOUnit smoke test complete");
    $finish(0);
  endseq);
endmodule
