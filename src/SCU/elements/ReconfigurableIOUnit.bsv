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
import MetaDataGenHelper::*;
import Transpose_tile::*;

// TODO SOMEDAY: If we can read select gen and meta data gen, we should presumably be able to write them as well. 

typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS; 

typedef 8 MAX_RANK;

function String pathForId(Int#(32) id);
    case (id)
        0: return "0.hex";
        1: return "1.hex";
        2: return "2.hex"; 
        3: return "3.hex";
        4: return "4.hex";
        5: return "5.hex";
        6: return "6.hex";
        7: return "7.hex";
        // ... expand as needed ...
        127: return "127.hex";
        default: return "";
    endcase
endfunction

function Tile mkHelloIOTile();
  Integer nn = valueOf(TMul#(TILE_SIZE, TILE_SIZE));
  Vector#(TMul#(TILE_SIZE, TILE_SIZE), Scalar) v = replicate(0);

  function Bit#(8) byteAt(Integer i);
    case (i)
      0:  return 8'h48; // H
      1:  return 8'h45; // E
      2:  return 8'h4C; // L
      3:  return 8'h4C; // L
      4:  return 8'h4F; // O
      5:  return 8'h5F; // _
      6:  return 8'h46; // F
      7:  return 8'h52; // R
      8:  return 8'h4F; // O
      9:  return 8'h4D; // M
      10: return 8'h5F; // _
      11: return 8'h49; // I
      12: return 8'h4F; // O
      13: return 8'h5F; // _
      14: return 8'h52; // R
      15: return 8'h44; // D
      default: return 8'h20; // space
    endcase
  endfunction

  for (Integer k = 0; k < nn && k < 16; k = k + 1)
    v[k] = unpack(zeroExtend(byteAt(k)));

  return pack(v);
endfunction

// Per-mode cfgs
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Vector#(8, UInt#(32)) out_shape; Vector#(8, UInt#(32)) stride; Bool transposed; Int#(32) file_path_id;} AR_LinearCfg deriving (Bits, FShow);
typedef struct { PortID output_idx; PortID pulse_in_idx; Vector#(8, UInt#(32)) tensor_shape; Vector#(8, UInt#(32)) out_shape; Vector#(8, UInt#(32)) stride; Bool transposed; Int#(32) file_path_id;} AR_DynCfg deriving (Bits, FShow);
typedef struct { PortID output_idx; PortID addr_in_idx; Bool transposed; Int#(32) base_addr; Int#(32) file_path_id; Int#(32) scale_row; Int#(32) scale_col; } AR_RandCfg deriving (Bits, FShow);
typedef struct { PortID input_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id;} AW_LinearCfg deriving (Bits, FShow);
typedef struct { PortID input_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) base_addr; Int#(32) file_path_id;} AW_RandCfg deriving (Bits, FShow);
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } SelectGenCfg deriving (Bits, FShow);
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } MetaDataGenCfg deriving (Bits, FShow);

// Per-mode States
typedef struct { Vector#(8, UInt#(32)) extent; Vector#(8, Bool) activeReg; Vector#(8, UInt#(32)) idxV; UInt#(4) lastDim; } AR_LinearState deriving (Bits, FShow);
typedef struct { } AR_DynState deriving (Bits, FShow);
typedef struct { } AR_RandState deriving (Bits, FShow);
typedef struct { } AW_LinearState deriving (Bits, FShow);
typedef struct { } AW_RandState deriving (Bits, FShow);
typedef struct { Int#(32) nextIdx; } SelectGenState deriving (Bits, FShow);
typedef struct { Int#(32) nextIdx; } MetaDataGenState deriving (Bits, FShow);

// ---------- Top-level config/state unions ----------
typedef union tagged {
    AR_LinearCfg    Tag_AR_Linear;
    AR_DynCfg       Tag_AR_Dynamic;
    AR_RandCfg      Tag_AR_Random;
    AW_LinearCfg    Tag_AW_Linear;
    AW_RandCfg      Tag_AW_Random;
    SelectGenCfg    Tag_SelectGen;
    MetaDataGenCfg  Tag_MetaDataGen;
} ReconfigurableIOUnitConfig deriving (Bits, FShow);

typedef union tagged {
    AR_LinearState    Tag_AR_Linear;
    AR_DynState       Tag_AR_Dynamic;
    AR_RandState      Tag_AR_Random;
    AW_LinearState    Tag_AW_Linear;
    AW_RandState      Tag_AW_Random;
    SelectGenState    Tag_SelectGen;
    MetaDataGenState  Tag_MetaDataGen;
} ReconfigurableIOUnitState deriving (Bits, FShow);

typedef enum {
    AR_Linear_Selected,
    AR_Dynamic_Selected,
    AR_Random_Selected,
    AW_Linear_Selected,
    AW_Random_Selected,
    SelectGen_Selected,
    MetaDataGen_Selected,
    None_Selected
} SelectedIOUnit deriving (Bits, Eq, FShow);

typedef Tuple2#(Maybe#(ReconfigurableIOUnitConfig), Maybe#(ReconfigurableIOUnitState)) ReconfigurableIOUnitSnapshot;

// ================== Generic child interface ==================
interface ReconfigurableIOUnitChild_IFC#(type cfgT, type stateT);
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
    method Bool active();
endinterface

// ================== Reader mode children (stubs) ==================
module mkAR_Linear#(Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, Reg#(SelectedIOUnit) selected_io_unit) 
    (ReconfigurableIOUnitChild_IFC#(AR_LinearCfg, AR_LinearState));

    let allocated = selected_io_unit == AR_Linear_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);

    // config parameters
    Reg#(PortID) output_idx <- mkReg(0);
    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) out_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) stride <- mkReg(replicate(0));
    Reg#(Bool) transposed <- mkReg(False);
    Reg#(Int#(32)) file_path_id <- mkReg(0);
    let out = outs[output_idx];

    Reg#(Bool) opened      <- mkReg(False);
    Reg#(Bool) metaReady   <- mkReg(False);
    Reg#(Bool) doneReading <- mkReg(False);

    Reg#(Vector#(8, UInt#(32))) extent <- mkReg(replicate(1));  // per-dim iteration count
    Reg#(Vector#(8, Bool))      activeReg <- mkReg(replicate(False));
    Reg#(Vector#(8, UInt#(32))) idxV   <- mkReg(replicate(0));  // current indices
    Reg#(UInt#(4))              lastDim <- mkReg(0);            // 1..8 = highest active dim+1


    // ---- helpers ----
    function UInt#(32) addrOf(UInt#(32) base, Vector#(8, UInt#(32)) strideV, Vector#(8, UInt#(32)) iV);
        UInt#(32) a = base;
        for (Integer d = 0; d < 8; d = d + 1) a = a + iV[d] * strideV[d];
        return a;
    endfunction

    function StopToken stopOf(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV);
        StopToken st = 0;
        Bool carry = True;  // pretend we add +1 to dim 0 after this emit
        for (Integer d = 0; d < 8; d = d + 1) begin
            if (actV[d]) begin
                Bool end_d = (iV[d] + 1 == extV[d]);
                if (carry && end_d) st = fromInteger(d + 1);
                carry = carry && end_d;
            end
        end
        return st;
    endfunction

    function Vector#(8, UInt#(32)) bump(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV);
        Vector#(8, UInt#(32)) o = iV;
        Bool carry = True;
        for (Integer d = 0; d < 8; d = d + 1) begin
            if (actV[d] && carry) begin
            if (o[d] + 1 < extV[d]) begin
                o[d]  = o[d] + 1;
                carry = False;
            end
            else begin
                o[d]  = 0; // roll and keep carry
            end
            end
        end
        return o;
    endfunction

    // ---- open once (you already had something like this) ----4
    rule init (!opened && allocated);
        // io.open("");                 // your source open
        doneReading <= False;
        opened <= True;
    endrule

    // ---- derive extent/active/lastDim from tensor_shape/out_shape ----
    rule derive_meta (opened && !metaReady);
        Vector#(8, UInt#(32)) ext = extent;
        Vector#(8, Bool)      act = activeReg;
        UInt#(4)              ld  = 0;

        for (Integer d = 0; d < 8; d = d + 1) begin
            let osh = out_shape[d];
            let tsh = tensor_shape[d];
            Bool a = (osh != 0 || tsh != 0);
            act[d] = a;
            ext[d] = (osh != 0) ? osh : ((tsh != 0) ? tsh : 1);
            if (a) ld = fromInteger(d + 1);
        end

        idxV     <= replicate(0);
        extent   <= ext;
        activeReg <= act;
        lastDim  <= ld;
        metaReady <= True;
    endrule

    // ---- main walker: generic 8-D (dim 0 fastest) ----
    rule run (allocated && opened && metaReady && !doneReading && out.notFull);
        let base_addr = 0; // TODO: if we ever want base addr
        let addr = addrOf(base_addr, stride, idxV);

        // TODO this is where we'd plug into ramulator or other timing sim. Note that we'll use addr * Tile size.

        // let mt <- io.readTileAt(addr); // Faking reading
        let mt = tagged Valid mkHelloIOTile();
        if (mt matches tagged Valid .tile) begin
            let st = stopOf(idxV, extent, activeReg);

            let t = transposed ? transpose_tile(tile) : tile;

            out.enq(ChannelMessage {
                body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st)
            });
            activityWire <= True;

            // finish if we just ended highest active dim
            if (st == unpack(zeroExtend(pack(lastDim))) && lastDim != 0) begin
                doneReading <= True;
            end
            else begin
                idxV <= bump(idxV, extent, activeReg);
            end
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
        if (allocated && opened) begin
            // r.close();
            opened <= False;
        end

        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AR_Linear .x) begin
            output_idx <= x.output_idx;
            tensor_shape <= x.tensor_shape;
            out_shape <= x.out_shape;
            stride <= x.stride;
            transposed <= x.transposed;
            file_path_id <= x.file_path_id;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AR_Linear .x) begin
                // state default
                idxV <= x.idxV;
                extent <= x.extent;
                activeReg <= x.activeReg;
                lastDim <= x.lastDim;
                metaReady <= True;
            end else begin
                // state default
                metaReady <= False;
            end
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin
            state = tagged Valid tagged Tag_AR_Linear AR_LinearState { idxV: idxV, extent: extent, activeReg: activeReg, lastDim: lastDim };
        end
        return state;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// module mkAR_Dynamic#(
//     Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
//     Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, Reg#(SelectedIOUnit) selected_io_unit
//   )(ReconfigurableIOUnitChild_IFC#(AddressReaderConfig, AddressReaderState));

//   let allocated = selected_io_unit == AR_Dynamic_Selected;

//   Wire#(Bool) activityWire <- mkDWire(False);

//   Reg#(Bool)       allocated       <- mkReg(False);
//   Reg#(PortID)     output_idx      <- mkReg(0);
//   Reg#(PortID)     pulse_in_idx    <- mkReg(0);
//   Reg#(StopToken)  rank            <- mkReg(0);
//   Reg#(UInt#(32))  shape_multiplier<- mkReg(1);
//   Reg#(UInt#(32))  base_addr       <- mkReg(0);
//   Reg#(Int#(32))   stride          <- mkReg(0);   // kept for future use
//   Reg#(Maybe#(AddressReaderState)) saved_state   <- mkReg(tagged Invalid);

//   Reg#(Bool)  opened      <- mkReg(False);
//   Reg#(Bool)  shapeReady  <- mkReg(False);
//   Reg#(Bool)  doneReading <- mkReg(False);

//   Reg#(Vector#(MAX_RANK, UInt#(32))) shape <- mkReg(replicate(1));
//   Reg#(Vector#(MAX_RANK, UInt#(32))) idx   <- mkReg(replicate(0));
//   Reg#(UInt#(32))  logical_left <- mkReg(0);
//   Reg#(UInt#(32))  sub_in_log   <- mkReg(0);

//   let out = outs[output_idx];
//   IOReader io <- mkIOReader(shape_file, tile_file);

//   function UInt#(32) i2u(Int#(32) x); return unpack(pack(x)); endfunction

//     function Vector#(MAX_RANK, UInt#(32)) lin2idx(UInt#(32) lin,
//                                                 Vector#(MAX_RANK, UInt#(32)) shp,
//                                                 UInt#(32) rk);
//     Vector#(MAX_RANK, UInt#(32)) o = replicate(0);
//     UInt#(32) rem = lin;
//     for (Integer di=0; di<valueOf(MAX_RANK); di=di+1)
//         if (fromInteger(di) < rk) begin
//         o[di] = rem % shp[di];
//         rem   = rem / shp[di];
//         end
//     return o;
//     endfunction

//     function StopToken compute_stop_stride(Vector#(MAX_RANK, UInt#(32)) idxV,
//                                         Vector#(MAX_RANK, UInt#(32)) shpV,
//                                         UInt#(32) rk, UInt#(32) step);
//     StopToken st = 0;
//     UInt#(32) carry = step;                   // add 'step' to dim0 with carry
//     for (Integer di=0; di<valueOf(MAX_RANK); di=di+1) begin
//         if (fromInteger(di) < rk && carry != 0) begin
//         UInt#(32) sum = idxV[di] + carry;
//         if (sum >= shpV[di]) st = fromInteger(di + 1);
//         carry = sum / shpV[di];
//         end
//     end
//     return st;
//     endfunction

//   // ---- helpers (duplicated from linear for locality) ----
//   function UInt#(32) product_prefix(Vector#(MAX_RANK, UInt#(32)) v, UInt#(32) rk);
//     UInt#(32) p = 1;
//     for (Integer i=0; i<valueOf(MAX_RANK); i=i+1)
//       if (fromInteger(i) < rk) p = p * v[i];
//     return p;
//   endfunction

//   // ---- open file once ---
//   rule init (!opened && allocated);
//     io.open("");
//     opened <= True;
//   endrule

//   // ---- read shape once ----
//   rule readShape (opened && !shapeReady);
//     let m <- io.readShape();
//     if (m matches tagged Valid .sh) begin
//       let rk  = tpl_1(sh);
//       let dsv = tpl_2(sh);
//       Vector#(MAX_RANK, UInt#(32)) shp = replicate(1);
//       for (Integer i = 0; i < valueOf(MAX_RANK); i = i + 1)
//         if (fromInteger(i) < rk) shp[i] = dsv[i];
//       shape        <= shp;
//       idx          <= replicate(0);
//       rank         <= truncate(rk);
//       logical_left <= product_prefix(shp, rk);
//       sub_in_log   <= 0;
//       shapeReady   <= True;
//       $display("AR_DYNAMIC: Shape rk=%0d d0=%0d d1=%0d ... logical_total=%0d", rk, shp[0], shp[1], product_prefix(shp, rk));
//     end
//   endrule

//   // ---- pulse-gated run: only fire when an input token is present ----
//   rule run (opened && allocated && shapeReady && !doneReading);
//     Bool activity = False;
//     $display("AR_DYNAMIC: Pulse received");

//     UInt#(32) total = product_prefix(shape, zeroExtend(rank));
//     UInt#(32) lin   = total - logical_left;              // current logical tile
//     UInt#(32) step  = (stride <= 0) ? 1 : i2u(stride);   // stride >= 1

//     if (logical_left == 0) begin
//       doneReading <= True;
//     end else begin
//         $display("AR_DYNAMIC: Read Tile at addr %0d", base_addr + product_prefix(shape, zeroExtend(rank)) - logical_left);
//       let addr = base_addr + product_prefix(shape, zeroExtend(rank)) - logical_left;

//       let mt <- io.readTileAt(addr);
//       if (mt matches tagged Valid .tile) begin
//         // consume the pulse only when we successfully emit a tile
//         ins[pulse_in_idx].deq;

//         StopToken st = 0;
//         Vector#(MAX_RANK, UInt#(32)) cur_idx = lin2idx(lin, shape, zeroExtend(rank));
//         if (sub_in_log + 1 == shape_multiplier) begin
//           st = compute_stop_stride(cur_idx, shape, zeroExtend(rank), step);
//         end

//         out.enq(ChannelMessage {
//           body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st)
//         });
//         activity = True;

//         if (sub_in_log + 1 == shape_multiplier) begin
//           UInt#(32) new_lin = lin + step;
//           if (new_lin > total) new_lin = total;
//           sub_in_log   <= 0;
//           idx          <= lin2idx(new_lin, shape, zeroExtend(rank));
//           logical_left <= total - new_lin;
//         end else begin
//           sub_in_log <= sub_in_log + 1;
//         end
//       end
//     end

//     activityWire <= activity;
//   endrule

//   method ActionValue#(Maybe#(AddressReaderState)) allocate(Tuple2#(Maybe#(AddressReaderConfig), Maybe#(AddressReaderState)) mcfg);
//     let old = saved_state;

//     if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AR_Dynamic) begin
//       allocated        <= True;
//       output_idx       <= cfg.common.output_idx;
//       rank             <= cfg.common.rank;
//       shape_multiplier <= cfg.common.shape_multiplier;
//       base_addr        <= cfg.common.base_addr;
//       doneReading      <= False;
//       shapeReady       <= False;

//       if (cfg.mode_cfg matches tagged Tag_AR_Dyn .dcfg) begin
//         pulse_in_idx <= truncate(unpack(pack(dcfg.input_idx)));
//         stride       <= dcfg.stride; // currently unused
//       end

//       if (tpl_2(mcfg) matches tagged Valid .st) begin
//         logical_left <= st.logical_left;
//       end
//     end else begin
//       allocated <= False;
//     end

//     return old;
//   endmethod

//   method Bool active() = activityWire;
// endmodule

// // ================== Random Reader (address-driven) ==================
// module mkAR_Random#(
//     Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
//     Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, Reg#(SelectedIOUnit) selected_io_unit
//   )(ReconfigurableIOUnitChild_IFC#(AddressReaderConfig, AddressReaderState));'

//     let allocated = selected_io_unit == AR_Random_Selected;

//   Wire#(Bool) activityWire <- mkDWire(False);

//   Reg#(Bool)       allocated        <- mkReg(False);
//   Reg#(PortID)     output_idx       <- mkReg(0);
//   Reg#(PortID)     addr_in_idx      <- mkReg(0);
//   Reg#(StopToken)  rank             <- mkReg(0);
//   Reg#(UInt#(32))  shape_multiplier <- mkReg(1);
//   Reg#(UInt#(32))  base_addr        <- mkReg(0);
//   Reg#(Maybe#(AddressReaderState)) saved_state <- mkReg(tagged Invalid);

//   Reg#(Bool)  opened      <- mkReg(False);
//   Reg#(Bool)  shapeReady  <- mkReg(False);

//   // Track sub-tiles if shape_multiplier > 1 (one request -> one sub-tile)
//   Reg#(UInt#(32))  sub_in_log <- mkReg(0);

//   Reg#(Vector#(MAX_RANK, UInt#(32))) shape <- mkReg(replicate(1));

//   let out = outs[output_idx];
//   IOReader io <- mkIOReader(shape_file, tile_file);

//   // ---- helpers ----
//   function UInt#(32) product_prefix(Vector#(MAX_RANK, UInt#(32)) v, UInt#(32) rk);
//     UInt#(32) p = 1;
//     for (Integer i=0; i<valueOf(MAX_RANK); i=i+1)
//       if (fromInteger(i) < rk) p = p * v[i];
//     return p;
//   endfunction

//   function Vector#(MAX_RANK, UInt#(32)) lin2idx(UInt#(32) lin,
//                                                 Vector#(MAX_RANK, UInt#(32)) shp,
//                                                 UInt#(32) rk);
//     Vector#(MAX_RANK, UInt#(32)) o = replicate(0);
//     UInt#(32) rem = lin;
//     for (Integer di=0; di<valueOf(MAX_RANK); di=di+1)
//       if (fromInteger(di) < rk) begin
//         o[di] = rem % shp[di];
//         rem   = rem / shp[di];
//       end
//     return o;
//   endfunction

//   function StopToken compute_stop_stride(Vector#(MAX_RANK, UInt#(32)) idxV,
//                                          Vector#(MAX_RANK, UInt#(32)) shpV,
//                                          UInt#(32) rk, UInt#(32) step);
//     StopToken st = 0;
//     UInt#(32) carry = step;     // simulate +step on dim0 with carry
//     for (Integer di=0; di<valueOf(MAX_RANK); di=di+1) begin
//       if (fromInteger(di) < rk && carry != 0) begin
//         UInt#(32) sum = idxV[di] + carry;
//         if (sum >= shpV[di]) st = fromInteger(di + 1);
//         carry = sum / shpV[di];
//       end
//     end
//     return st;
//   endfunction

//   // ---- open file once ----
//   rule init (!opened && allocated);
//     io.open("");
//     opened <= True;
//   endrule

//   // ---- read shape once ----
//   rule readShape (opened && !shapeReady);
//     let m <- io.readShape();
//     if (m matches tagged Valid .sh) begin
//       let rk  = tpl_1(sh);
//       let dsv = tpl_2(sh);
//       Vector#(MAX_RANK, UInt#(32)) shp = replicate(1);
//       for (Integer i = 0; i < valueOf(MAX_RANK); i = i + 1)
//         if (fromInteger(i) < rk) shp[i] = dsv[i];
//       shape       <= shp;
//       rank        <= truncate(rk);
//       sub_in_log  <= 0;
//       shapeReady  <= True;
//       $display("AR_RANDOM: Shape rk=%0d d0=%0d d1=%0d ... total=%0d",
//                rk, shp[0], shp[1], product_prefix(shp, rk));
//     end
//   endrule

//   // ---- one address request -> one tile at base_addr + addr ----
//   rule run (opened && allocated && shapeReady);
//     Bool activity = False;

//     let req_msg = ins[addr_in_idx].first;
//     UInt#(32) lin = truncate(unpack(pack(req_msg)));          // interpret low 32b as logical index
//     let addr = base_addr + lin;
//     let mt <- io.readTileAt(addr);

//     if (mt matches tagged Valid .tile) begin
//       // consume request only on success
//       ins[addr_in_idx].deq;

//       StopToken st = 0;
//       if (sub_in_log + 1 == shape_multiplier) begin
//         Vector#(MAX_RANK, UInt#(32)) cur_idx = lin2idx(lin, shape, zeroExtend(rank));
//         st = compute_stop_stride(cur_idx, shape, zeroExtend(rank), 1);
//       end

//       out.enq(ChannelMessage {
//         body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st)
//       });
//       activity = True;

//       // advance sub-tile counter (request-per-subtile semantics)
//       if (sub_in_log + 1 == shape_multiplier)
//         sub_in_log <= 0;
//       else
//         sub_in_log <= sub_in_log + 1;

//       $display("AR_RANDOM: addr=%0d lin=%0d sub=%0d/%0d st=%0d",
//                addr, lin, sub_in_log, shape_multiplier, st);
//     end

//     activityWire <= activity;
//   endrule

//   method ActionValue#(Maybe#(AddressReaderState)) allocate(Tuple2#(Maybe#(AddressReaderConfig), Maybe#(AddressReaderState)) mcfg);
//     let old = saved_state;

//     if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AR_Random) begin
//       allocated        <= True;
//       output_idx       <= cfg.common.output_idx;
//       rank             <= cfg.common.rank;
//       shape_multiplier <= cfg.common.shape_multiplier;
//       base_addr        <= cfg.common.base_addr;
//       sub_in_log       <= 0;
//       shapeReady       <= False;

//       if (cfg.mode_cfg matches tagged Tag_AR_Rand .rcfg) begin
//         addr_in_idx <= truncate(unpack(pack(rcfg.input_idx)));
//       end
//     end else begin
//       allocated <= False;
//     end

//     return old;
//   endmethod

//   method Bool active() = activityWire;
// endmodule

// // ================== Linear Writer ==================
// module mkAW_Linear#(
//     Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
//     Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,   // unused, kept for symmetry
//     Reg#(SelectedIOUnit) selected_io_unit
//   )(ReconfigurableIOUnitChild_IFC#(AddressWriterConfig, AddressWriterState));

//     let allocated = selected_io_unit == AW_Linear_Selected;

//   Wire#(Bool) activityWire <- mkDWire(False);

//   Reg#(Bool)       allocated        <- mkReg(False);
//   Reg#(PortID)     input_idx        <- mkReg(0);
//   Reg#(StopToken)  rank             <- mkReg(0);
//   Reg#(UInt#(32))  base_addr        <- mkReg(0);
//   Reg#(UInt#(32))  shape_multiplier <- mkReg(1);

//   Reg#(UInt#(32))  pad_left         <- mkReg(0);   // zeros to emit before first real tile
//   Reg#(UInt#(32))  lin              <- mkReg(0);   // logical tile index (post-pad)
//   Reg#(UInt#(32))  sub_in_log       <- mkReg(0);   // 0..shape_multiplier-1

//   Reg#(UInt#(32))  rk_obs     <- mkReg(0);
//   Vector#(MAX_RANK, Reg#(UInt#(32))) dimCnt <- replicateM(mkReg(0));
//   Vector#(MAX_RANK, Reg#(UInt#(32))) dimLen <- replicateM(mkReg(0));
//   Reg#(StopToken)  cfg_rank         <- mkReg(0);

//   Reg#(Bool)      shape_written <- mkReg(False);
//   Reg#(UInt#(32)) rk_expect     <- mkReg(0);

//   IOEncoder#(Bit#(256)) enc <- mkIOEncoder();      // appends to tiles.hex

//   Reg#(Bool) inited <- mkReg(False);

//   rule init (allocated && !inited);
//     $display("Init called");
//       enc.init_shape(shape_file);
//       enc.init_tiles(tile_file);
//       inited <= True;
//   endrule

//   // pad zeros up to base_addr
//   rule padZeros (inited && allocated && (pad_left > 0));
//     $display("Pad zeros called");
//     enc.writeTile(tile_file, 0);
//     pad_left <= pad_left - 1;
//     activityWire <= True;
//     $display("AW_LINEAR: padded zero @ addr=%0d (remain %0d)", base_addr - pad_left, pad_left - 1);
//   endrule

//   // consume one input tile -> write
//   rule run (inited && allocated && (pad_left == 0));
//     $display("Run called");
//     Bool activity = False;
//     let m = ins[input_idx].first;

//     if (m.body matches tagged Tag_Data .d &&&
//         tpl_1(d) matches tagged Tag_Tile .tile) begin
//       enc.writeTile(tile_file, tile);
//       ins[input_idx].deq;
//       activity = True;

//       // advance within the logical tile
//       let last_sub = (sub_in_log + 1 == shape_multiplier);
//       if (last_sub) begin
//         // ---- infer shape from stop-token (logical indexing) ----
//         StopToken stTok = tpl_2(d);
//         UInt#(32) uSt   = zeroExtend(stTok);

//         // next observed rank
//         UInt#(32) rk_hint = zeroExtend(cfg_rank);
//         UInt#(32) rk_next = (uSt > rk_obs) ? uSt : rk_obs;
//         if (rk_hint > rk_next) rk_next = rk_hint;

//         // local copies
//         Vector#(MAX_RANK, UInt#(32)) c  = replicate(0);
//         Vector#(MAX_RANK, UInt#(32)) dl = replicate(0);
//         for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//           c[i]  = dimCnt[i];
//           dl[i] = dimLen[i];
//         end
//         // count one logical tile along dim0
//         c[0] = c[0] + 1;

//         // fold carries up to uSt
//         for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//           if (uSt >= fromInteger(i+1)) begin
//             UInt#(32) len_i = (c[i] == 0) ? 1 : c[i];
//             dl[i] = len_i;                 // << update every time
//             c[i]  = 0;
//             if (fromInteger(i+1) < valueOf(MAX_RANK)) c[i+1] = c[i+1] + 1;
//           end
//         end

//         // commit counters/lengths and rank
//         for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//           dimCnt[i] <= c[i];
//           dimLen[i] <= dl[i];
//         end
//         rk_obs <= rk_next;

//         // (re)write shape when something new is learned
//         let rkE = rk_expect;
//         Bool stream_end = (rkE != 0) && (uSt >= rkE);

//         if (stream_end && !shape_written) begin
//         Vector#(8, UInt#(32)) dimsW = replicate(0);
//         for (Integer i=0; i<8; i=i+1) begin
//             if (fromInteger(i) < rkE) begin
//             // expect all dimLen[0..rkE-1] to be discovered now
//             UInt#(32) v = (fromInteger(i) < valueOf(MAX_RANK)) ? dl[i] : 1;
//             dimsW[i] = (v == 0) ? 1 : v;   // safety fallback
//             end
//         end
//         enc.writeShape(shape_file, (rkE), dimsW);   // <- write ONCE at stream end
//         shape_written <= True;
//         $display("AW_LINEAR: FINAL writeShape rank=%0d dims0=%0d dims1=%0d ...", rkE, dimsW[0], dimsW[1]);
//         end

//         // advance logical index AFTER handling shape
//         sub_in_log <= 0;
//         lin        <= lin + 1;
//       end
//       else begin
//         sub_in_log <= sub_in_log + 1;
//       end

//       $display("AW_LINEAR: wrote tile @ addr=%0d  lin=%0d  sub=%0d/%0d",
//                base_addr + lin, lin, sub_in_log, shape_multiplier);
//     end
//     else begin
//       ins[input_idx].deq; // drop non-data safely
//       activity = True;
//     end

//     activityWire <= activity;
//   endrule

//   method ActionValue#(Maybe#(AddressWriterState)) allocate(
//       Tuple2#(Maybe#(AddressWriterConfig), Maybe#(AddressWriterState)) mcfg);
//     if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AW_Linear) begin
//       allocated        <= True;
//       input_idx        <= cfg.common.input_idx;
//       rank             <= cfg.common.rank;
//       base_addr        <= cfg.common.base_addr;
//       lin              <= 0;
//       sub_in_log       <= 0;
//       rk_expect     <= zeroExtend(cfg.common.rank);  // REQUIRED to detect end-of-stream
//       shape_written <= False;
//       inited <= False;

//       if (cfg.mode_cfg matches tagged Tag_AW_Linear .lcfg) begin
//         shape_multiplier <= lcfg.shape_multiplier;
//       end

//       // plan to output base_addr zeros first
//       pad_left <= cfg.common.base_addr;
//       $display("Allocate called");
//     end else begin
//       allocated <= False;
//     end
//     return tagged Invalid; // no state kept/exported
//   endmethod

//   method Bool active() = activityWire;
// endmodule

// // ================== Dynamic Writer (pulse-gated, stride-aware) ==================
// module mkAW_Dynamic#(
//     Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
//     Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,   // unused; kept for symmetry
//     Reg#(SelectedIOUnit) selected_io_unit
//   )(ReconfigurableIOUnitChild_IFC#(AddressWriterConfig, AddressWriterState));

//     let allocated = selected_io_unit == AW_Dynamic_Selected;

//   Wire#(Bool) activityWire <- mkDWire(False);

//   Reg#(Bool)       allocated        <- mkReg(False);
//   Reg#(PortID)     data_in_idx      <- mkReg(0);   // tiles + stop-tokens
//   Reg#(PortID)     pulse_in_idx     <- mkReg(0);   // pulse port (advance trigger)
//   Reg#(StopToken)  cfg_rank         <- mkReg(0);   // expected rank (from cfg.common.rank)
//   Reg#(UInt#(32))  base_addr        <- mkReg(0);
//   Reg#(UInt#(32))  shape_multiplier <- mkReg(1);
//   Reg#(Int#(32))   stride_cfg       <- mkReg(1);

//   // tracking file position & logical indexing
//   Reg#(UInt#(32))  lin_written  <- mkReg(0); // number of tiles (incl. pad) already written
//   Reg#(UInt#(32))  pad_left     <- mkReg(0); // zeros to emit before first real tile
//   Reg#(UInt#(32))  lin          <- mkReg(0); // current logical index (after pad)
//   Reg#(UInt#(32))  sub_in_log   <- mkReg(0); // 0..shape_multiplier-1

//   // shape inference via stop-tokens
//   Reg#(UInt#(32))  rk_obs       <- mkReg(0);
//   Vector#(MAX_RANK, Reg#(UInt#(32))) dimCnt <- replicateM(mkReg(0));
//   Vector#(MAX_RANK, Reg#(UInt#(32))) dimLen <- replicateM(mkReg(0));
//   Reg#(Bool)       shape_written <- mkReg(False);

//   IOEncoder#(Bit#(256)) enc <- mkIOEncoder();

//   Reg#(Bool) inited <- mkReg(False);

//   function UInt#(32) i2u(Int#(32) x); return unpack(pack(x)); endfunction

//   // Ensure stream/file position is contiguous: pad zeros up to target absolute 'addr'
//   function Action padUpTo(UInt#(32) addr);
//     return action
//       while (lin_written < addr) begin
//         enc.writeTile(tile_file, 0);
//         lin_written <= lin_written + 1;
//         activityWire <= True;
//         $display("AW_DYNAMIC: gap pad @ addr=%0d", lin_written);
//       end
//     endaction;
//   endfunction

//   // stop-token–driven shape inference (same as AW_Linear)
//   function Action handleStopToken(StopToken stTok);
//     return action
//       UInt#(32) uSt = zeroExtend(stTok);
//       UInt#(32) rk_hint = zeroExtend(cfg_rank);
//       UInt#(32) rk_next = (uSt > rk_obs) ? uSt : rk_obs;
//       if (rk_hint > rk_next) rk_next = rk_hint;

//       Vector#(MAX_RANK, UInt#(32)) c  = replicate(0);
//       Vector#(MAX_RANK, UInt#(32)) dl = replicate(0);
//       for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//         c[i]  = dimCnt[i];
//         dl[i] = dimLen[i];
//       end

//       c[0] = c[0] + 1; // one logical tile along dim0

//       for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//         if (uSt >= fromInteger(i+1)) begin
//           UInt#(32) len_i = (c[i] == 0) ? 1 : c[i];
//           dl[i] = len_i;
//           c[i]  = 0;
//           if (fromInteger(i+1) < valueOf(MAX_RANK)) c[i+1] = c[i+1] + 1;
//         end
//       end

//       for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//         dimCnt[i] <= c[i];
//         dimLen[i] <= dl[i];
//       end
//       rk_obs <= rk_next;

//       // write final shape once the stream end is detected
//       Bool stream_end = (cfg_rank != 0) && (uSt >= zeroExtend(cfg_rank));
//       if (stream_end && !shape_written) begin
//         Vector#(8, UInt#(32)) dimsW = replicate(0);
//         for (Integer i=0; i<8; i=i+1) begin
//           if (fromInteger(i) < cfg_rank) begin
//             UInt#(32) v = (fromInteger(i) < valueOf(MAX_RANK)) ? dl[i] : 1;
//             dimsW[i] = (v == 0) ? 1 : v;
//           end
//         end
//         enc.writeShape(shape_file, zeroExtend(cfg_rank), dimsW);
//         shape_written <= True;
//         $display("AW_DYNAMIC: FINAL writeShape rank=%0d dims0=%0d dims1=%0d ...",
//                 cfg_rank, dimsW[0], dimsW[1]);
//       end
//     endaction;
//   endfunction

//   // --- init IO files once
//   rule init (allocated && !inited);
//     enc.init_shape(shape_file);
//     enc.init_tiles(tile_file);
//     inited <= True;
//   endrule

//   // --- global pad up to base_addr first
//   rule padZeros (inited && allocated && pad_left > 0);
//     enc.writeTile(tile_file, 0);
//     pad_left   <= pad_left - 1;
//     lin_written<= lin_written + 1;
//     activityWire <= True;
//     $display("AW_DYNAMIC: base pad @ addr=%0d (remain %0d)", lin_written-1, pad_left-1);
//   endrule

//   // --- pulse-gated run: need both pulse and a data tile; handles sub-tiles
//   rule run (inited && allocated && (pad_left == 0)
//             && ins[pulse_in_idx].notEmpty && ins[data_in_idx].notEmpty);
//     Bool activity = False;

//     // consume pulse only on a successful write (will deq below)
//     let m = ins[data_in_idx].first;

//     if (m.body matches tagged Tag_Data .d &&&
//         tpl_1(d) matches tagged Tag_Tile .tile) begin

//       // Absolute address = base + lin (logical)
//       UInt#(32) addr = base_addr + lin;

//       // Fill any skipped positions with zeros
//       padUpTo(addr);

//       // Now write the real tile
//       enc.writeTile(tile_file, tile);
//       lin_written <= addr + 1;
//       activity = True;

//       // consume inputs
//       ins[data_in_idx].deq;
//       ins[pulse_in_idx].deq;

//       // shape inference only on the *last* sub-tile of a logical tile
//       if (sub_in_log + 1 == shape_multiplier) begin
//         handleStopToken(tpl_2(d));
//       end

//       // advance sub/lin according to stride
//       let step = (stride_cfg <= 0) ? 1 : i2u(stride_cfg);
//       if (sub_in_log + 1 == shape_multiplier) begin
//         sub_in_log <= 0;
//         lin        <= lin + step;
//       end else begin
//         sub_in_log <= sub_in_log + 1;
//       end

//       $display("AW_DYNAMIC: wrote @ abs=%0d lin=%0d sub=%0d/%0d",
//                addr, lin, sub_in_log, shape_multiplier);
//     end
//     else begin
//       // drop non-data safely
//       ins[data_in_idx].deq;
//       ins[pulse_in_idx].deq;
//       activity = True;
//     end

//     activityWire <= activity;
//   endrule

//   method ActionValue#(Maybe#(AddressWriterState)) allocate(
//       Tuple2#(Maybe#(AddressWriterConfig), Maybe#(AddressWriterState)) mcfg);
//     if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AW_Dynamic) begin
//       allocated        <= True;
//       data_in_idx      <= cfg.common.input_idx;
//       cfg_rank         <= cfg.common.rank;
//       base_addr        <= cfg.common.base_addr;
//       shape_multiplier <= case (cfg.mode_cfg) matches
//                             tagged Tag_AW_Dyn .dcfg: dcfg.shape_multiplier;
//                             default: 1;
//                           endcase;

//       // pulse port + stride from mode_cfg
//       if (cfg.mode_cfg matches tagged Tag_AW_Dyn .dcfg) begin
//         pulse_in_idx <= truncate(unpack(pack(dcfg.input_idx)));
//         stride_cfg   <= dcfg.stride;
//       end

//       // reset counters
//       lin_written   <= 0;
//       pad_left      <= cfg.common.base_addr;
//       lin           <= 0;
//       sub_in_log    <= 0;

//       // shape inference state
//       rk_obs        <= 0;
//       for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//         dimCnt[i] <= 0;
//         dimLen[i] <= 0;
//       end
//       shape_written <= False;
//       inited        <= False;
//       $display("AW_DYNAMIC: allocate base=%0d mult=%0d stride=%0d data_in=%0d pulse_in=%0d",
//                base_addr, shape_multiplier, stride_cfg, data_in_idx, pulse_in_idx);
//     end else begin
//       allocated <= False;
//     end
//     return tagged Invalid;
//   endmethod

//   method Bool active() = activityWire;
// endmodule


// // ================== Random Writer (addr-driven: one request -> one sub-tile) ==================
// module mkAW_Random#(
//     Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
//     Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,   // unused; kept for symmetry
//     Reg#(SelectedIOUnit) selected_io_unit
//   )(ReconfigurableIOUnitChild_IFC#(AddressWriterConfig, AddressWriterState));

//     let allocated = selected_io_unit == AW_Random_Selected;

//   Wire#(Bool) activityWire <- mkDWire(False);

//   Reg#(Bool)       allocated        <- mkReg(False);
//   Reg#(PortID)     data_in_idx      <- mkReg(0);  // tiles + stop-tokens
//   Reg#(PortID)     addr_in_idx      <- mkReg(0);  // logical index requests
//   Reg#(StopToken)  cfg_rank         <- mkReg(0);
//   Reg#(UInt#(32))  base_addr        <- mkReg(0);
//   Reg#(UInt#(32))  shape_multiplier <- mkReg(1);

//   // track file position and subtile counting (request-per-subtile)
//   Reg#(UInt#(32))  lin_written  <- mkReg(0);
//   Reg#(UInt#(32))  pad_left     <- mkReg(0);
//   Reg#(UInt#(32))  sub_in_log   <- mkReg(0);

//   // shape inference via stop-tokens
//   Reg#(UInt#(32))  rk_obs       <- mkReg(0);
//   Vector#(MAX_RANK, Reg#(UInt#(32))) dimCnt <- replicateM(mkReg(0));
//   Vector#(MAX_RANK, Reg#(UInt#(32))) dimLen <- replicateM(mkReg(0));
//   Reg#(Bool)       shape_written <- mkReg(False);

//   IOEncoder#(Bit#(256)) enc <- mkIOEncoder();
//   Reg#(Bool) inited <- mkReg(False);

//   // Ensure stream/file position is contiguous: pad zeros up to target absolute 'addr'
//   function Action padUpTo(UInt#(32) addr);
//     return action
//       while (lin_written < addr) begin
//         enc.writeTile(tile_file, 0);
//         lin_written <= lin_written + 1;
//         activityWire <= True;
//         $display("AW_RANDOM: gap pad @ addr=%0d", lin_written);
//       end
//     endaction;
//   endfunction

//   // stop-token–driven shape inference (same as AW_Linear)
//   function Action handleStopToken(StopToken stTok);
//     return action
//       UInt#(32) uSt = zeroExtend(stTok);
//       UInt#(32) rk_hint = zeroExtend(cfg_rank);
//       UInt#(32) rk_next = (uSt > rk_obs) ? uSt : rk_obs;
//       if (rk_hint > rk_next) rk_next = rk_hint;

//       Vector#(MAX_RANK, UInt#(32)) c  = replicate(0);
//       Vector#(MAX_RANK, UInt#(32)) dl = replicate(0);
//       for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//         c[i]  = dimCnt[i];
//         dl[i] = dimLen[i];
//       end

//       c[0] = c[0] + 1; // one logical tile along dim0

//       for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//         if (uSt >= fromInteger(i+1)) begin
//           UInt#(32) len_i = (c[i] == 0) ? 1 : c[i];
//           dl[i] = len_i;
//           c[i]  = 0;
//           if (fromInteger(i+1) < valueOf(MAX_RANK)) c[i+1] = c[i+1] + 1;
//         end
//       end

//       for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//         dimCnt[i] <= c[i];
//         dimLen[i] <= dl[i];
//       end
//       rk_obs <= rk_next;

//       Bool stream_end = (cfg_rank != 0) && (uSt >= zeroExtend(cfg_rank));
//       if (stream_end && !shape_written) begin
//         Vector#(8, UInt#(32)) dimsW = replicate(0);
//         for (Integer i=0; i<8; i=i+1) begin
//           if (fromInteger(i) < cfg_rank) begin
//             UInt#(32) v = (fromInteger(i) < valueOf(MAX_RANK)) ? dl[i] : 1;
//             dimsW[i] = (v == 0) ? 1 : v;
//           end
//         end
//         enc.writeShape(shape_file, zeroExtend(cfg_rank), dimsW);
//         shape_written <= True;
//         $display("AW_RANDOM: FINAL writeShape rank=%0d dims0=%0d dims1=%0d ...",
//                 cfg_rank, dimsW[0], dimsW[1]);
//       end
//     endaction;
//   endfunction

//   // --- init IO files once
//   rule init (allocated && !inited);
//     enc.init_shape(shape_file);
//     enc.init_tiles(tile_file);
//     inited <= True;
//   endrule

//   // --- base padding
//   rule padZeros (inited && allocated && pad_left > 0);
//     enc.writeTile(tile_file, 0);
//     pad_left    <= pad_left - 1;
//     lin_written <= lin_written + 1;
//     activityWire <= True;
//     $display("AW_RANDOM: base pad @ addr=%0d (remain %0d)", lin_written-1, pad_left-1);
//   endrule

//   // --- one address request + one data tile -> write one sub-tile at base + addr
//   rule run (inited && allocated && (pad_left == 0)
//             && ins[addr_in_idx].notEmpty && ins[data_in_idx].notEmpty);
//     Bool activity = False;

//     let req = ins[addr_in_idx].first;
//     UInt#(32) lin = truncate(unpack(pack(req))); // interpret low 32b as logical index
//     let m = ins[data_in_idx].first;

//     if (m.body matches tagged Tag_Data .d &&&
//         tpl_1(d) matches tagged Tag_Tile .tile) begin

//       UInt#(32) addr = base_addr + lin;

//       // fill gaps if any
//       padUpTo(addr);

//       // write the tile
//       enc.writeTile(tile_file, tile);
//       lin_written <= addr + 1;
//       activity = True;

//       // consume inputs
//       ins[addr_in_idx].deq;
//       ins[data_in_idx].deq;

//       // shape inference only on last sub-tile of a logical tile
//       if (sub_in_log + 1 == shape_multiplier) begin
//         handleStopToken(tpl_2(d));
//         sub_in_log <= 0;
//       end else begin
//         sub_in_log <= sub_in_log + 1;
//       end

//       $display("AW_RANDOM: wrote @ abs=%0d lin=%0d sub=%0d/%0d",
//                addr, lin, sub_in_log, shape_multiplier);
//     end
//     else begin
//       // drop non-data safely
//       ins[data_in_idx].deq;
//       ins[addr_in_idx].deq;
//       activity = True;
//     end

//     activityWire <= activity;
//   endrule

//   method ActionValue#(Maybe#(AddressWriterState)) allocate(
//       Tuple2#(Maybe#(AddressWriterConfig), Maybe#(AddressWriterState)) mcfg);
//     if (tpl_1(mcfg) matches tagged Valid .cfg &&& cfg.mode == AW_Random) begin
//       allocated        <= True;
//       data_in_idx      <= cfg.common.input_idx; // tile stream
//       cfg_rank         <= cfg.common.rank;
//       base_addr        <= cfg.common.base_addr;

//       if (cfg.mode_cfg matches tagged Tag_AW_Rand .rcfg) begin
//         addr_in_idx      <= truncate(unpack(pack(rcfg.input_idx))); // request port
//         shape_multiplier <= rcfg.shape_multiplier;
//       end else begin
//         addr_in_idx      <= 0;
//         shape_multiplier <= 1;
//       end

//       // reset counters
//       lin_written   <= 0;
//       pad_left      <= cfg.common.base_addr;
//       sub_in_log    <= 0;

//       // shape inference state
//       rk_obs        <= 0;
//       for (Integer i=0; i<valueOf(MAX_RANK); i=i+1) begin
//         dimCnt[i] <= 0;
//         dimLen[i] <= 0;
//       end
//       shape_written <= False;
//       inited        <= False;

//       $display("AW_RANDOM: allocate base=%0d mult=%0d data_in=%0d addr_in=%0d",
//                base_addr, shape_multiplier, data_in_idx, addr_in_idx);
//     end else begin
//       allocated <= False;
//     end
//     return tagged Invalid;
//   endmethod

//   method Bool active() = activityWire;
// endmodule

// ================== SelectGen child (stub) ==================

// TODO: Tensor shape affects stop tokens in theory! If we have more than just a Batch dim. 
module mkSelectGen#(
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,
    Reg#(SelectedIOUnit) selected_io_unit
  )(ReconfigurableIOUnitChild_IFC#(SelectGenCfg, SelectGenState));

    let allocated = selected_io_unit == SelectGen_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);

    Reg#(PortID)     output_idx  <- mkReg(0);
    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Int#(32))  file_path_id <- mkReg(0);

    Reg#(Int#(32)) nextIdx <- mkReg(0);
    Reg#(Bool) opened <- mkReg(False);

    let out = outs[output_idx];

    // file-backed selector reader
    SelectGenReader r <- mkSelectGenReader();

    rule kick_open (allocated && !opened);
        r.open(pathForId(file_path_id));
        nextIdx <= 0;
        opened <= True;
        $display("SELECTGEN: opened selector file id=%0d", file_path_id);
    endrule

    // read once, emit once
    rule stream (allocated && opened && r.ready() && nextIdx < 64);
        let sel128 <- r.read(nextIdx);
        Bit#(256) tile = zeroExtend(pack(sel128));
        StopToken st = (nextIdx == 63) ? 4 : 3;
        // StopToken st = 3;  // set your EOS token as needed
        out.enq(ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st) });
        nextIdx <= nextIdx + 1;
        activityWire <= True;
    endrule

    rule close_when_done (opened && nextIdx == 64);
        r.close();
        opened <= False;
    endrule

    // ------- IFace -------
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
        if (allocated && opened) begin
            r.close();
            opened <= False;
        end

        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_SelectGen .x) begin
            output_idx <= x.output_idx;
            tensor_shape <= x.tensor_shape;
            file_path_id <= x.file_path_id;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_SelectGen .x) begin
                nextIdx <= x.nextIdx;
            end else begin
                nextIdx <= 0;
            end
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin
            state = tagged Valid tagged Tag_SelectGen SelectGenState{ nextIdx: nextIdx };
        end
        return state;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== MetaDataGen child (stub) ==================

// TODO: Tensor shape affects stop tokens in theory! If we have more than just a Batch dim. 
module mkMetaDataGen#(
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,
    Reg#(SelectedIOUnit) selected_io_unit
  )(ReconfigurableIOUnitChild_IFC#(MetaDataGenCfg, MetaDataGenState));

    let allocated = selected_io_unit == MetaDataGen_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);

    Reg#(PortID)     output_idx  <- mkReg(0);
    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Int#(32))  file_path_id <- mkReg(0);

    Reg#(Int#(32)) nextIdx <- mkReg(0);
    Reg#(Bool) opened <- mkReg(False);

    let out = outs[output_idx];

    // file-backed metadata reader
    MetaDataGenReader r <- mkMetaDataGenReader();

    rule kick_open (allocated && !opened);
        r.open(pathForId(file_path_id));
        nextIdx <= 0;
        opened <= True;
        $display("SELECTGEN: opened selector file id=%0d", file_path_id);
    endrule

    // read once, emit once
    rule stream (allocated && opened && r.ready() && nextIdx < 64);
        let sel128 <- r.read(nextIdx);
        Bit#(256) tile = zeroExtend(pack(sel128));
        StopToken st = (nextIdx == 63) ? 4 : 3;
        // StopToken st = 3;  // set your EOS token as needed
        out.enq(ChannelMessage { body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st) });
        nextIdx <= nextIdx + 1;
        activityWire <= True;
    endrule

    rule close_when_done (opened && nextIdx == 64);
        r.close();
        opened <= False;
    endrule

    // ------- IFace -------
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
        if (allocated && opened) begin
            r.close();
            opened <= False;
        end

        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_MetaDataGen .x) begin
            output_idx <= x.output_idx;
            tensor_shape <= x.tensor_shape;
            file_path_id <= x.file_path_id;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_MetaDataGen .x) begin
                nextIdx <= x.nextIdx;
            end else begin
                nextIdx <= 0;
            end
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin
            state = tagged Valid tagged Tag_MetaDataGen MetaDataGenState{ nextIdx: nextIdx };
        end
        return state;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// function SelectedIOUnit get_selected_io(ReconfigurableIOUnitSnapshot snapshot);
//     if (tpl_1(snapshot) matches tagged Valid .v) begin 
//         case (v) matches
//             tagged Tag_AR_Linear .x: return AR_Linear_Selected;
//             tagged Tag_AR_Dynamic .x: return AR_Dynamic_Selected;
//             tagged Tag_AR_Random .x: return AR_Random_Selected;
//             tagged Tag_AW_Linear .x: return AW_Linear_Selected;
//             tagged Tag_AW_Random .x: return AW_Random_Selected;
//             tagged Tag_SelectGen .x: return SelectGen_Selected;
//             tagged Tag_MetaNodeGen .x: return MetaNodeGen_Selected;
//         endcase
//     end else begin 
//         return None_Selected;
//     end
// endfunction 

// ================== Top-level wrapper ==================
// interface ReconfigurableIOUnit_IFC;
//     method ActionValue#(Maybe#(ReconfigurableIOUnitState)) configure(ReconfigurableIOUnitSnapshot new_config);
//     method Bool active();
// endinterface

// module mkReconfigurableIOUnit#(
// Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) inputs,
// Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outputs,
// Bit#(4) id
// ) (ReconfigurableIOUnit_IFC);

//     Reg#(SelectedIOUnit) selected_io_unit <- mkReg(None_Selected);
//     PulseWire reconfiguring <- mkPulseWire;

//     let ar_linear <- mkAR_Linear(outputs, selected_io_unit);
//     let ar_dynamic <- mkAR_Dynamic(inputs, outputs, selected_io_unit);
//     let ar_random <- mkAR_Random(inputs, outputs, selected_io_unit);
//     let aw_linear <- mkAW_Linear(inputs, outputs, selected_io_unit);
//     let aw_random <- mkAW_Random(inputs, outputs, selected_io_unit);
//     let select_gen <- mkSelectGen(outputs, selected_io_unit);
//     let meta_node_gen <- mkMetaNodeGen(outputs, selected_io_unit);

//     rule pass_any if (selected_io_unit == None_Selected && !reconfiguring);
//         for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
//             if (inputs[i].notEmpty &&& outputs[i].notFull) begin 
//                 outputs[i].enq(inputs[i].first);
//                 inputs[i].deq;
//             end
//         end
//     endrule

//     method ActionValue#(Maybe#(ReconfigurableIOUnitState)) configure(ReconfigurableIOUnitSnapshot new_config);
//         reconfiguring.send();
//         selected_io_unit <= get_selected_io(new_config);
//         if (tpl_1(new_config) matches tagged Valid .v) begin 
//             $display("Put IO Unit into configuration ", fshow(v));
//         end 

//         Vector#(7, Maybe#(ReconfigurableIOUnitState)) c_old;
//         c_old[0] <- ar_linear.allocate(new_config);
//         c_old[1] <- ar_dynamic.allocate(new_config);
//         c_old[2] <- ar_random.allocate(new_config);
//         c_old[3] <- aw_linear.allocate(new_config);
//         c_old[4] <- aw_random.allocate(new_config);
//         c_old[5] <- select_gen.allocate(new_config);
//         c_old[6] <- meta_node_gen.allocate(new_config);

//         Maybe#(ReconfigurableIOUnitState) c_to_store = tagged Invalid;
//         for (UInt#(32) i = 0; i < 7; i = i + 1) begin 
//             if (c_old[i] matches tagged Valid .c) begin 
//                 c_to_store = c_old[i];
//             end 
//         end

//         return c_to_store;
//     endmethod

//     method Bool active();
//         return ar_linear.active() || ar_dynamic.active() || ar_random.active() || aw_linear.active() || aw_random.active() || select_gen.active() || meta_node_gen.active();
//     endmethod

// endmodule













































module mkAR_Linear_CountTest(Empty);

    // --- Wiring ---
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);
    Reg#(SelectedIOUnit) selected <- mkReg(AR_Linear_Selected);
    let dut <- mkAR_Linear(outs, selected);
    let outQ = outs[0];

    // --- Build a config: active dims = {0,1,2}
    // extent[0] = tensor_shape[0] = 4
    // extent[1] = tensor_shape[1] = 2
    // extent[2] = out_shape[2]    = 3
    // others 0 => inactive
    Vector#(8, UInt#(32)) tsh = replicate(0);
    Vector#(8, UInt#(32)) osh = replicate(0);
    Vector#(8, UInt#(32)) str = replicate(0);
    tsh[0] = 4;  // TX
    tsh[1] = 2;  // TY
    osh[2] = 3;  // OX
    // strides don't matter for this count test, but set nonzero to be sane
    str[0] = 1; str[1] = 4; str[2] = 8;

    AR_LinearCfg cfg = AR_LinearCfg{
        output_idx: 0
    , tensor_shape: tsh
    , out_shape:    osh
    , stride:       str
    , transposed:   False
    , file_path_id: 0
    };

    // --- Expecteds ---
    function UInt#(32) prodExtents(Vector#(8, UInt#(32)) ts, Vector#(8, UInt#(32)) os);
        UInt#(32) p = 1;
        for (Integer d=0; d<8; d=d+1) begin
        UInt#(32) e = (os[d] != 0) ? os[d] : ((ts[d] != 0) ? ts[d] : 1);
        if (os[d] != 0 || ts[d] != 0) p = p * e;   // active dims only
        end
        return p;
    endfunction

    function UInt#(4) lastActiveDim(Vector#(8, UInt#(32)) ts, Vector#(8, UInt#(32)) os);
        UInt#(4) ld = 0;
        for (Integer d=0; d<8; d=d+1)
        if (os[d] != 0 || ts[d] != 0) ld = fromInteger(d+1);
        return ld;
    endfunction

    UInt#(32) expect_count = prodExtents(tsh, osh);      // 4*2*3 = 24
    UInt#(4)  expect_last  = lastActiveDim(tsh, osh);    // dims {0,1,2} -> 3

    // --- Drive allocate once (cfg=Valid, state=Invalid) ---
    Reg#(Bool) didAlloc <- mkReg(False);
    rule do_alloc (!didAlloc);
        let _ <- dut.allocate(tuple2(tagged Valid tagged Tag_AR_Linear cfg, tagged Invalid));
        didAlloc <= True;
    endrule

    // --- Drain & check ---
    Reg#(UInt#(32)) seen <- mkReg(0);
    Reg#(UInt#(32)) cc   <- mkReg(0);

    rule tick; cc <= cc + 1; endrule

    rule drain (outQ.notEmpty);
        let m = outQ.first; outQ.deq;

        StopToken st = 0;
        if (m.body matches tagged Tag_Data .d) st = tpl_2(d);
        else $fatal(1, "Unexpected message kind");

        // Count one
        seen <= seen + 1;

        // On final, stop token must match expect_last
        if (seen + 1 == expect_count) begin
        if (st != unpack(zeroExtend(pack(expect_last)))) $fatal(1, "Bad final StopToken: got %0d want %0d", st, expect_last);
        $display("PASS: emitted %0d tiles with final ST=%0d by cc=%0d", expect_count, st, cc);
        $finish(0);
        end
        else begin
        // Before final, stop token must not be the last-dim marker
        if (st == unpack(zeroExtend(pack(expect_last)))) $fatal(1, "Early final StopToken at seen=%0d", seen);
        end
    endrule

    // --- Timeout guard ---
    rule timeout (cc > 20000);
        $fatal(1, "Timeout: seen=%0d expected=%0d", seen, expect_count);
    endrule
endmodule

// module mkDynamicReaderTest(Empty);

//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

//   let reader <- mkAR_Dynamic(ins, outs, 0, 1);

//   function AddressReaderConfig mkDynCfg(UInt#(32) out_idx, UInt#(32) rankVal, UInt#(32) mult, UInt#(32) base, UInt#(32) in_idx, Int#(32) stride);
//     return AddressReaderConfig{
//       mode: AR_Dynamic,
//       common: AddressReaderCommon{
//         output_idx: fromInteger(0) + truncate(out_idx),
//         rank:       truncate(rankVal),
//         shape_multiplier: mult,
//         base_addr:  base
//       },
//       mode_cfg: tagged Tag_AR_Dyn AR_DynCfg{
//         stride:     stride,
//         input_idx:  unpack(truncate(pack(in_idx))) // Int#(32) from UInt
//       }
//     };
//   endfunction

//   function AddressReaderState mkState(UInt#(32) logical_left);
//     return AddressReaderState{ logical_left: logical_left };
//   endfunction

//   // Treat an all-zero message as a pulse (payload ignored by mkAR_Dynamic)
//   function ChannelMessage mkPulseMsg(); return unpack(0); endfunction

//   function Action drainOne(FIFOF#(ChannelMessage) q, Integer port);
//     return action
//       if (q.notEmpty) begin
//         let m = q.first; q.deq;
//         $display("[OUT %0d] %s", port, fshow(m));
//       end
//     endaction;
//   endfunction

//   Reg#(UInt#(32)) cycles      <- mkReg(0);
//   Reg#(UInt#(32)) pulses_sent <- mkReg(0);
//   let pulse_port = 0;

//   mkAutoFSM(
//     seq
//       // Configure: out=0, rank from file, mult=1, base=0, pulse input port=0
//       action
//         let _ <- reader.allocate(tuple2(tagged Valid mkDynCfg(0, 0, 1, 1, fromInteger(pulse_port), 2),
//                                         tagged Valid mkState(0)));
//       endaction

//       // Run: emit a pulse every 3 cycles; drain outputs every cycle
//       while (cycles < 512) seq
//         action
//           if (cycles % 15 == 1 && ins[pulse_port].notFull) begin
//             ins[pulse_port].enq(mkPulseMsg());
//             pulses_sent <= pulses_sent + 1;
//             $display("[IN  %0d] pulse %0d", pulse_port, pulses_sent + 1);
//           end
//           for (Integer p = 0; p < valueOf(NUM_OUTPUTS); p=p+1) drainOne(outs[p], p);
//           cycles <= cycles + 1;
//         endaction
//       endseq

//       action $finish(0); endaction
//     endseq
//   );

// endmodule

// module mkRandomReaderTest(Empty);

//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

//   let reader <- mkAR_Random(ins, outs, 0, 1);

//   function AddressReaderConfig mkRandCfg(UInt#(32) out_idx, UInt#(32) rankVal, UInt#(32) mult, UInt#(32) base, UInt#(32) in_idx);
//     return AddressReaderConfig{
//       mode: AR_Random,
//       common: AddressReaderCommon{
//         output_idx: fromInteger(0) + truncate(out_idx),
//         rank:       truncate(rankVal),
//         shape_multiplier: mult,
//         base_addr:  base
//       },
//       mode_cfg: tagged Tag_AR_Rand AR_RandCfg{
//         input_idx:  unpack(truncate(pack(in_idx))) // Int#(32) from UInt
//       }
//     };
//   endfunction

//   function ChannelMessage mkAddrMsg(UInt#(32) a);
//     return unpack(zeroExtend(pack(a)));  // encode address in low bits
//   endfunction

//   function Action drainOne(FIFOF#(ChannelMessage) q, Integer port);
//     return action
//       if (q.notEmpty) begin
//         let m = q.first; q.deq;
//         $display("[OUT %0d] %s", port, fshow(m));
//       end
//     endaction;
//   endfunction

//   // pseudo-random request stream over 0..5 (works with a 2x3 dataset)
//   function UInt#(32) reqGen(UInt#(32) n); return (n * 5 + 1) % 6; endfunction

//   Reg#(UInt#(32)) cycles      <- mkReg(0);
//   Reg#(UInt#(32)) reqs_sent   <- mkReg(0);
//   let req_port = 0;

//   mkAutoFSM(
//     seq
//       // Configure: out=0, rank from file, mult=1, base=0, request input=0
//       action
//         let _ <- reader.allocate(tuple2(tagged Valid mkRandCfg(0, 0, 1, 0, fromInteger(req_port)),
//                                         tagged Invalid));
//       endaction

//       // Issue an address request every 7 cycles
//       while (cycles < 512) seq
//         action
//           if (cycles % 7 == 1 && ins[req_port].notFull) begin
//             let addr = reqGen(reqs_sent);
//             ins[req_port].enq(mkAddrMsg(addr));
//             reqs_sent <= reqs_sent + 1;
//             $display("[IN  %0d] addr %0d (req %0d)", req_port, addr, reqs_sent + 1);
//           end

//           for (Integer p = 0; p < valueOf(NUM_OUTPUTS); p=p+1) drainOne(outs[p], p);
//           cycles <= cycles + 1;
//         endaction
//       endseq

//       action $finish(0); endaction
//     endseq
//   );
// endmodule

// module mkLinearWriterTest(Empty);

//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

//   let writer <- mkAW_Linear(ins, outs, 0, 1);

//   // AW config helper
//   function AddressWriterConfig mkWCfg(UInt#(32) in_idx, UInt#(32) rankVal, UInt#(32) mult, UInt#(32) base);
//     return AddressWriterConfig{
//       mode: AW_Linear,
//       common: AddressWriterCommon{
//         input_idx:  truncate(in_idx),
//         output_idx: 0,                 // unused
//         rank:       truncate(rankVal),
//         base_addr:  base
//       },
//       mode_cfg: tagged Tag_AW_Linear AW_LinearCfg{
//         shape_multiplier: mult,
//         base_addr:        base       // ignored by writer (uses common.base_addr)
//       }
//     };
//   endfunction

//   // Build a data message with a 256-bit tile (stoptoken ignored by writer)
//   function ChannelMessage mkMsg(Bit#(256) t, StopToken st);
//     return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
//   endfunction

//   // sample tiles
//   Bit#(256) t0 = 256'hccc3456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
//   Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

//   Reg#(UInt#(32)) cycles <- mkReg(0);
//   Reg#(UInt#(32)) sent   <- mkReg(0);

//   mkAutoFSM(
//     seq
//       // Configure writer: input=0, mult=1, base_addr=3 (pads three zeros first)
//       action
//           let _ <- writer.allocate(tuple2(tagged Valid mkWCfg(0, 3, 1, 3), tagged Invalid));
//       endaction

//       // Feed 6 tiles, one every 5 cycles
//       while (cycles < 200) seq
//         action
//           if (cycles % 5 == 1 && sent < 6) begin
//             case (sent)
//               0: ins[0].enq(mkMsg(t0, 0));
//               1: ins[0].enq(mkMsg(t1, 1));
//               2: ins[0].enq(mkMsg(t2, 0));
//               3: ins[0].enq(mkMsg(t3, 1));
//               4: ins[0].enq(mkMsg(t4, 0));
//               5: ins[0].enq(mkMsg(t5, 3));
//             endcase
//             sent <= sent + 1;
//             $display("[IN ] enq tile %0d", sent);
//           end
//           cycles <= cycles + 1;
//         endaction
//       endseq

//       action $finish(0); endaction
//     endseq
//   );
// endmodule

// // ================== Dynamic Writer Test ==================
// module mkDynamicWriterTest(Empty);

//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

//   // Use separate files (ids) from other tests to avoid clobbering
//   let writer <- mkAW_Dynamic(ins, outs, 2, 3);

//   function AddressWriterConfig mkDynWCfg(UInt#(32) data_in_idx
//                                        , UInt#(32) rankVal
//                                        , UInt#(32) mult
//                                        , UInt#(32) base
//                                        , UInt#(32) pulse_in_idx
//                                        , Int#(32)  stride);
//     return AddressWriterConfig{
//       mode: AW_Dynamic,
//       common: AddressWriterCommon{
//         input_idx:  truncate(data_in_idx),
//         output_idx: 0,
//         rank:       truncate(rankVal),
//         base_addr:  base
//       },
//       mode_cfg: tagged Tag_AW_Dyn AW_DynCfg{
//         shape_multiplier: mult,
//         base_addr:        base,     // writer ignores; uses common.base_addr
//         stride:           stride,
//         input_idx:        unpack(truncate(pack(pulse_in_idx)))
//       }
//     };
//   endfunction

//   function ChannelMessage mkMsg(Bit#(256) t, StopToken st);
//     return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
//   endfunction
//   function ChannelMessage mkPulse(); return unpack(0); endfunction

//   // sample tiles + stop tokens (same pattern as linear writer test)
//   Bit#(256) t0 = 256'hccc3456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
//   Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

//   Reg#(UInt#(32)) cycles <- mkReg(0);
//   Reg#(UInt#(32)) sent   <- mkReg(0);

//   let data  = 0;  // data tiles port
//   let pulse = 1;  // pulses port

//   mkAutoFSM(
//     seq
//       // Configure: data_in=0, rank=3, mult=1, base=2 (pads two zeros first), pulse_in=1, stride=1
//       action
//         let _ <- writer.allocate(tuple2(tagged Valid mkDynWCfg(fromInteger(data), 3, 1, 2, fromInteger(pulse), 1),
//                                         tagged Invalid));
//       endaction

//       // Drive: every 5 cycles enqueue (pulse + data) if space; send 6 tiles
//       while (cycles < 300) seq
//         action
//           if (cycles % 5 == 1 && sent < 6) begin
//             // pulse
//             ins[pulse].enq(mkPulse());

//             // data (tile + stop token)
//             case (sent)
//               0: ins[data].enq(mkMsg(t0, 0));
//               1: ins[data].enq(mkMsg(t1, 1));
//               2: ins[data].enq(mkMsg(t2, 0));
//               3: ins[data].enq(mkMsg(t3, 1));
//               4: ins[data].enq(mkMsg(t4, 0));
//               5: ins[data].enq(mkMsg(t5, 3)); // closes dims up to rank
//             endcase

//             $display("[DW] enq pulse+tile %0d", sent);
//             sent <= sent + 1;
//           end
//           cycles <= cycles + 1;
//         endaction
//       endseq

//       action $finish(0); endaction
//     endseq
//   );
// endmodule


// // ================== Random Writer Test ==================
// module mkRandomWriterTest(Empty);

//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

//   // Separate files (ids)
//   let writer <- mkAW_Random(ins, outs, 4, 5);

//   function AddressWriterConfig mkRandWCfg(UInt#(32) data_in_idx
//                                          , UInt#(32) rankVal
//                                          , UInt#(32) mult
//                                          , UInt#(32) base
//                                          , UInt#(32) addr_in_idx);
//     return AddressWriterConfig{
//       mode: AW_Random,
//       common: AddressWriterCommon{
//         input_idx:  truncate(data_in_idx), // data tiles
//         output_idx: 0,
//         rank:       truncate(rankVal),
//         base_addr:  base
//       },
//       mode_cfg: tagged Tag_AW_Rand AW_RandCfg{
//         shape_multiplier: mult,
//         base_addr:        base, // ignored by writer
//         input_idx:        unpack(truncate(pack(addr_in_idx))) // address port
//       }
//     };
//   endfunction

//   function ChannelMessage mkMsg(Bit#(256) t, StopToken st);
//     return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
//   endfunction
//   function ChannelMessage mkAddr(UInt#(32) a); return unpack(zeroExtend(pack(a))); endfunction

//   // tiles + stop tokens (same as above)
//   Bit#(256) t0 = 256'hccc3456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
//   Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

//   Reg#(UInt#(32)) cycles <- mkReg(0);
//   Reg#(UInt#(32)) sent   <- mkReg(0);

//   let data = 0;  // tiles
//   let addr = 1;  // logical indices

//   mkAutoFSM(
//     seq
//       // Configure: data_in=0, rank=3, mult=1, base=1 (pads one zero), addr_in=1
//       action
//         let _ <- writer.allocate(tuple2(tagged Valid mkRandWCfg(fromInteger(data), 3, 1, 1, fromInteger(addr)),
//                                         tagged Invalid));
//       endaction

//       // Issue (address + matching data) every 6 cycles; addresses 0..5 in order
//       while (cycles < 300) seq
//         action
//           if (cycles % 6 == 1 && sent < 6) begin
//             // address
//             ins[addr].enq(mkAddr(sent));

//             // data aligned with requested logical index (stop tokens define logical boundaries)
//             case (sent)
//               0: ins[data].enq(mkMsg(t0, 0));
//               1: ins[data].enq(mkMsg(t1, 1));
//               2: ins[data].enq(mkMsg(t2, 0));
//               3: ins[data].enq(mkMsg(t3, 1));
//               4: ins[data].enq(mkMsg(t4, 0));
//               5: ins[data].enq(mkMsg(t5, 3));
//             endcase

//             $display("[RW] enq addr=%0d + tile %0d", sent, sent);
//             sent <= sent + 1;
//           end
//           cycles <= cycles + 1;
//         endaction
//       endseq

//       action $finish(0); endaction
//     endseq
//   );
// endmodule

module mkSelectGenTest(Empty);
  // ----------------- Test helpers -----------------

  function Action write64Lines(Int#(32) id, UInt#(128) base);
    return action
      File f <- $fopen(pathForId(id), "w");
      if (f == InvalidFile) $fatal(1, "cannot open %0s", pathForId(id));
      for (Integer i = 0; i < 64; i = i + 1) begin
        $fdisplay(f, "%032h", base + fromInteger(i));
      end
      $fclose(f);
    endaction;
  endfunction

  // ----------------- DUT plumbing -----------------
  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  Reg#(SelectedIOUnit) selected_io_unit <- mkReg(None_Selected);
  let sg <- mkSelectGen(outs, selected_io_unit);

  // Config
  Int#(32)    sel_file = 6;
  UInt#(128)  base_sel = 128'hDEADBEEFCAFEBABE0123456789ABCDEF;

  function ReconfigurableIOUnitConfig mkSGCfg(UInt#(32) out_idx, Vector#(8, UInt#(32)) tshape, Int#(32) fid);
    return tagged Tag_SelectGen SelectGenCfg{
      output_idx: unpack(pack(truncate(out_idx))),
      tensor_shape: tshape,
      file_path_id: fid
    };
  endfunction

  // ----------------- Scoreboard -----------------
  Reg#(UInt#(32)) cc      <- mkReg(0);
  Reg#(UInt#(7))  seen    <- mkReg(0);
  Reg#(Bool)      done    <- mkReg(False);

  rule tick; cc <= cc + 1; endrule

  // 1) Create 64-line selector file
  rule make_file (cc == 0);
    write64Lines(sel_file, base_sel);
  endrule

  // 2) Allocate SelectGen
  rule alloc (cc == 1);
    $display("called allocate");
    Vector#(8, UInt#(32)) tshape = replicate(0);
    let _ <- sg.allocate(tuple2(tagged Valid mkSGCfg(0, tshape, unpack(zeroExtend(pack(sel_file)))), tagged Invalid));
    selected_io_unit <= SelectGen_Selected;
  endrule

  // 3) Drain 64 outputs from outs[0]
  rule drain (!done && outs[0].notEmpty);
    let m = outs[0].first; outs[0].deq;

    if (m.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Tile .tile) begin
      Bit#(256) t  = tile;
      StopToken st = tpl_2(d);

      UInt#(128) low128 = unpack(truncate(t[127:0]));
      UInt#(128) want   = base_sel + zeroExtend(seen);

      // Check payload
      if (low128 != want) $fatal(1, "mismatch idx=%0d got=%032h want=%032h", seen, low128, want);

      // Check EOS: only last line should carry end token (expect 3)
      if (seen != 63 && st != 3)  $fatal(1, "unexpected ST before end: idx=%0d st=%0d", seen, st);
      if (seen == 63 && st != 4) $fatal(1, "missing ST at end: st=%0d", st);

      seen <= seen + 1;
      if (seen == 63) done <= True;
    end
    else begin
      $fatal(1, "unexpected message kind");
    end
  endrule

  // 4) Finish or timeout
  rule finish (done);
    $display("SUCCESS: received 64 selectors by cc=%0d", cc);
    $finish(0);
  endrule

  rule timeout (cc > 20000 && !done);
    $fatal(1, "timeout: no completion by cc=%0d (seen=%0d)", cc, seen);
  endrule
endmodule

module mkMetaDataGenTest(Empty);
  // ----------------- Test helpers -----------------

  function Action write64Lines(Int#(32) id, Int#(32) base);
    return action
      File f <- $fopen(pathForId(id), "w");
      if (f == InvalidFile) $fatal(1, "cannot open %0s", pathForId(id));
      for (Integer i = 0; i < 64; i = i + 1) begin
        $fdisplay(f, "%08h", base + fromInteger(i));
      end
      $fclose(f);
    endaction;
  endfunction

  // ----------------- DUT plumbing -----------------
  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  Reg#(SelectedIOUnit) selected_io_unit <- mkReg(None_Selected);
  let mdg <- mkMetaDataGen(outs, selected_io_unit);

  // Config
  Int#(32)  sel_file = 5;
  Int#(32)  base_sel = 32'hDEADBEEF;

  function ReconfigurableIOUnitConfig mkMDGCfg(UInt#(32) out_idx, Vector#(8, UInt#(32)) tshape, Int#(32) fid);
    return tagged Tag_MetaDataGen MetaDataGenCfg{
      output_idx: unpack(pack(truncate(out_idx))),
      tensor_shape: tshape,
      file_path_id: fid
    };
  endfunction

  // ----------------- Scoreboard -----------------
  Reg#(UInt#(32)) cc      <- mkReg(0);
  Reg#(UInt#(7))  seen    <- mkReg(0);
  Reg#(Bool)      done    <- mkReg(False);

  rule tick; cc <= cc + 1; endrule

  // 1) Create 64-line selector file
  rule make_file (cc == 0);
    write64Lines(sel_file, base_sel);
  endrule

  // 2) Allocate MetaDataGen
  rule alloc (cc == 1);
    $display("called allocate");
    Vector#(8, UInt#(32)) tshape = replicate(0);
    let _ <- mdg.allocate(tuple2(tagged Valid mkMDGCfg(0, tshape, unpack(zeroExtend(pack(sel_file)))), tagged Invalid));
    selected_io_unit <= MetaDataGen_Selected;
  endrule

  // 3) Drain 64 outputs from outs[0]
  rule drain (!done && outs[0].notEmpty);
    let m = outs[0].first; outs[0].deq;

    if (m.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Tile .tile) begin
      Bit#(256) t  = tile;
      StopToken st = tpl_2(d);

      Int#(32) low32 = unpack(truncate(t[31:0]));
      Int#(32) want   = base_sel + zeroExtend(unpack(pack(seen)));

      // Check payload
      if (low32 != want) $fatal(1, "mismatch idx=%0d got=%032h want=%032h", seen, low32, want);

      // Check EOS: only last line should carry end token (expect 3)
      if (seen != 63 && st != 3)  $fatal(1, "unexpected ST before end: idx=%0d st=%0d", seen, st);
      if (seen == 63 && st != 4) $fatal(1, "missing ST at end: st=%0d", st);

      seen <= seen + 1;
      if (seen == 63) done <= True;
    end
    else begin
      $fatal(1, "unexpected message kind");
    end
  endrule

  // 4) Finish or timeout
  rule finish (done);
    $display("SUCCESS: received 64 selectors by cc=%0d", cc);
    $finish(0);
  endrule

  rule timeout (cc > 20000 && !done);
    $fatal(1, "timeout: no completion by cc=%0d (seen=%0d)", cc, seen);
  endrule
endmodule

// module mkIOUnitSmokeTest(Empty);

//   // Fabric
//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage))  ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage))  outs <- replicateM(mkFIFOF);

//   // Files: assume 0/1 exist for AR (shape/tiles). SelectGen uses file 6.
//   let iou <- mkReconfigurableIOUnit(ins, outs, 0, 0, 1);

//   // For SelectGen file creation
//   SelectGenEncoder#(Bit#(256)) sgen <- mkSelectGenEncoder();
//   UInt#(7) sel_file = 6;
//   UInt#(128) selector = 128'hFEEDFACE_CAFEBABE_01234567_89ABCDEF;

//   // Helpers ---------------------------------------------------------
//   function Action drainAll();
//     return action
//       for (Integer p=0; p<valueOf(NUM_OUTPUTS); p=p+1) begin
//         if (outs[p].notEmpty) begin
//           let m = outs[p].first; outs[p].deq;
//           $display("[OUT %0d] %s", p, fshow(m));
//         end
//       end
//     endaction;
//   endfunction

//   // Build snapshots for configure()
//   function ReconfigurableIOUnitSnapshot snapAR(AddressReaderConfig c);
//     return tuple2(tagged Valid (tagged Tag_AR c), tagged Invalid);
//   endfunction
//   function ReconfigurableIOUnitSnapshot snapAW(AddressWriterConfig c);
//     return tuple2(tagged Valid (tagged Tag_AW c), tagged Invalid);
//   endfunction
//   function ReconfigurableIOUnitSnapshot snapSG(SelectGenConfig c);
//     return tuple2(tagged Valid (tagged Tag_SG c), tagged Invalid);
//   endfunction

//   // Quick cfg builders
//   function AddressReaderConfig mkCfgAR(UInt#(32) out_idx, UInt#(32) base);
//     return AddressReaderConfig{
//       mode: AR_Linear,
//       common: AddressReaderCommon{
//         output_idx: truncate(out_idx), rank: 0, shape_multiplier: 1, base_addr: base
//       },
//       mode_cfg: tagged Tag_AR_Linear AR_LinearCfg{}
//     };
//   endfunction

//   function AddressWriterConfig mkCfgAW_L(UInt#(32) in_idx, UInt#(32) base, UInt#(32) rankVal);
//     return AddressWriterConfig{
//       mode: AW_Linear,
//       common: AddressWriterCommon{
//         input_idx: truncate(in_idx), output_idx: 0, base_addr: base, rank: truncate(rankVal)
//       },
//       mode_cfg: tagged Tag_AW_Linear AW_LinearCfg{ shape_multiplier: 1, base_addr: base }
//     };
//   endfunction

//   function SelectGenConfig mkCfgSG(UInt#(32) out_idx, UInt#(32) rankVal);
//     return SelectGenConfig{
//       input_idx: 0, output_idx: unpack(pack(truncate(out_idx))), rank: rankVal
//     };
//   endfunction

//   // Data builder
//   function ChannelMessage mkTile(Bit#(256) t, StopToken st);
//     return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
//   endfunction

//   // Tiles for AW
//   Bit#(256) t0 = 256'hccc3456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef; // replace ... with your preferred pattern
//   Bit#(256) t1 = 256'h8883456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef;

//   Reg#(UInt#(32)) cyc <- mkReg(0);
//   Reg#(UInt#(32)) phase <- mkReg(0);

//   mkAutoFSM(seq
//     // --- Phase 0: prepare SelectGen file ---
//     sgen.init(sel_file);
//     sgen.write(sel_file, selector);
//     sgen.close();

//     // --- Phase 1: SelectGen via IOUnit.configure ---
//     action
//       let _ <- iou.configure(snapSG(mkCfgSG(0, 2)));
//       $display("[CFG] SelectGen configured");
//     endaction

//     // Run some cycles to emit SG tile
//     while (cyc < 64) seq
//       action
//         drainAll();
//         cyc <= cyc + 1;
//       endaction
//     endseq
//     action cyc <= 0; endaction

//     // --- Phase 2: AW_Linear via IOUnit.configure; feed two tiles on ins[0] ---
//     action
//       let _ <- iou.configure(snapAW(mkCfgAW_L(0, 3 /*pad 3 zeros*/, 3 /*rank hint*/)));
//       $display("[CFG] AW_Linear configured");
//     endaction
//     // Feed tiles every 4 cycles
//     while (cyc < 40) seq
//       action
//         if (cyc == 5 && ins[0].notFull) ins[0].enq(mkTile(t0, 1)); // st=1
//         if (cyc == 9 && ins[0].notFull) ins[0].enq(mkTile(t1, 3)); // st=3 -> stream end
//         drainAll();
//         cyc <= cyc + 1;
//       endaction
//     endseq
//     action cyc <= 0; endaction

//     // --- Phase 3: AR_Linear via IOUnit.configure (reads from files 0/1) ---
//     action
//       let _ <- iou.configure(snapAR(mkCfgAR(0, 0)));
//       $display("[CFG] AR_Linear configured");
//     endaction
//     while (cyc < 256) seq
//       action
//         drainAll();
//         cyc <= cyc + 1;
//       endaction
//     endseq

//     $display("[DONE] IOUnit smoke test complete");
//     $finish(0);
//   endseq);
// endmodule
