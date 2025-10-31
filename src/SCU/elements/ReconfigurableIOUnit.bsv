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
// Must expand address (given in logical terms) to physical address here using scale factors
typedef struct { PortID output_idx; PortID addr_in_idx; Bool transposed; Int#(32) base_addr; Int#(32) file_path_id; Int#(32) scale_row; Int#(32) scale_col; } AR_RandCfg deriving (Bits, FShow);
typedef struct { PortID input_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id;} AW_LinearCfg deriving (Bits, FShow);
typedef struct { PortID input_data_idx; PortID input_addr_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) base_addr; Int#(32) file_path_id; Int#(32) scale_row; Int#(32) scale_col; } AW_RandCfg deriving (Bits, FShow);
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } SelectGenCfg deriving (Bits, FShow);
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } MetaDataGenCfg deriving (Bits, FShow);

// Per-mode States
typedef struct { Vector#(8, UInt#(32)) extent; Vector#(8, Bool) activeReg; Vector#(8, UInt#(32)) idxV; UInt#(4) lastDim; } AR_LinearState deriving (Bits, FShow);
typedef struct { Vector#(8, UInt#(32)) extent; Vector#(8, Bool) activeReg; Vector#(8, UInt#(32)) idxV; UInt#(4) lastDim; } AR_DynState deriving (Bits, FShow);
typedef struct { UInt#(32) r; UInt#(32) c; } AR_RandState deriving (Bits, FShow);
typedef struct { UInt#(32) seen; } AW_LinearState deriving (Bits, FShow);
typedef struct { UInt#(32) seen; UInt#(32) curAddr; } AW_RandState deriving (Bits, FShow);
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

module mkAR_Dynamic#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, Reg#(SelectedIOUnit) selected_io_unit
  )(ReconfigurableIOUnitChild_IFC#(AR_DynCfg, AR_DynState));

    let allocated = selected_io_unit == AR_Dynamic_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);

    // config parameters
    Reg#(PortID) output_idx <- mkReg(0);
    Reg#(PortID) pulse_in_idx <- mkReg(0);
    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) out_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) stride <- mkReg(replicate(0));
    Reg#(Bool) transposed <- mkReg(False);
    Reg#(Int#(32)) file_path_id <- mkReg(0);
    let out = outs[output_idx];
    let in = ins[pulse_in_idx];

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

    rule run (allocated && opened && metaReady && !doneReading && out.notFull && in.notEmpty);
        in.deq(); // pulse in dequeue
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

        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AR_Dynamic .x) begin
            output_idx <= x.output_idx;
            pulse_in_idx <= x.pulse_in_idx;
            tensor_shape <= x.tensor_shape;
            out_shape <= x.out_shape;
            stride <= x.stride;
            transposed <= x.transposed;
            file_path_id <= x.file_path_id;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AR_Dynamic .x) begin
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
            state = tagged Valid tagged Tag_AR_Dynamic AR_DynState { idxV: idxV, extent: extent, activeReg: activeReg, lastDim: lastDim };
        end
        return state;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== Random Reader (address-driven) ==================
module mkAR_Random#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, Reg#(SelectedIOUnit) selected_io_unit
  )(ReconfigurableIOUnitChild_IFC#(AR_DynCfg, AR_DynState));

    let allocated = selected_io_unit == AR_Dynamic_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);

    // config parameters
    Reg#(PortID) output_idx <- mkReg(0);
    Reg#(PortID) addr_in_idx <- mkReg(0);
    Reg#(Bool) transposed <- mkReg(False);
    Reg#(Int#(32)) base_addr <- mkReg(0);
    Reg#(Int#(32)) file_path_id <- mkReg(0);
    Reg#(Int#(32)) scale_row <- mkReg(0);
    Reg#(Int#(32)) scale_col <- mkReg(0);
    let out = outs[output_idx];
    let in = ins[addr_in_idx];

    Reg#(Bool) opened      <- mkReg(False);
    Reg#(Bool) metaReady   <- mkReg(False);

    // Per-request (logical address) expansion state
    Reg#(Bool)      haveReq     <- mkReg(False);
    Reg#(Scalar) logicalAddr <- mkReg(0);
    Reg#(UInt#(32)) blockBase   <- mkReg(0);  // first physical line for this logical tile
    Reg#(UInt#(32)) sr_u        <- mkReg(0);  // scale_row (u32)
    Reg#(UInt#(32)) sc_u        <- mkReg(0);  // scale_col (u32)
    Reg#(UInt#(32)) blkTiles    <- mkReg(0);  // sr*sc
    Reg#(UInt#(32)) r           <- mkReg(0);  // row in current block
    Reg#(UInt#(32)) c           <- mkReg(0);  // col in current block

    function UInt#(32) toU32(Int#(32) x); return unpack(pack(x)); endfunction

    // StopToken semantics:
    //  0 -> no boundary; 1 -> ended inner dim (col); 2 -> ended both col and row (end of block)
    function StopToken stopFor(UInt#(32) r_i, UInt#(32) c_i, UInt#(32) sr_i, UInt#(32) sc_i);
        StopToken st = 0;
        Bool endC = (c_i + 1 == sc_i);
        Bool endR = (r_i + 1 == sr_i);
        if (endC) st = 1;
        if (endC && endR) st = 2;
        return st;
    endfunction

    // Physical line index inside the file for (logicalAddr, r, c)
    function UInt#(32) physLine(UInt#(32) base_u, Scalar logA, UInt#(32) sr, UInt#(32) sc, UInt#(32) r_i, UInt#(32) c_i, Bool tpose);
        UInt#(32) rr = tpose ? c_i : r_i;
        UInt#(32) cc = tpose ? r_i : c_i;
        UInt#(32) perBlk = sr * sc;
        return base_u + (unpack(zeroExtend(pack(logA))) * perBlk) + (rr * sc) + cc;
    endfunction

    // open once (hook your file/ram backend here)
    rule init (!opened && allocated);
        opened      <= True;
    endrule
    
    // one-time meta calc (just cache sr/sc/perBlock as u32)
    rule derive_meta (opened && !metaReady);
        let sr = toU32(scale_row);
        let sc = toU32(scale_col);
        sr_u      <= sr;
        sc_u      <= sc;
        blkTiles  <= sr * sc;
        metaReady <= True;
    endrule

    // Latch next logical address (address is in units of logical tiles)
    rule recv_addr (allocated && opened && metaReady && !haveReq && in.notEmpty);
        let m = in.first;
        if (m.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Scalar .s) begin
            logicalAddr <= s;
            blockBase   <= toU32(base_addr);   // added at physLine
            r <= 0; c <= 0;
            haveReq <= True;
        end
        in.deq;
        activityWire <= True;
    endrule

    // Emit next tile for current request (expands sr*sc tiles per logical address)
    rule emit_block_tile (allocated && opened && metaReady && haveReq && out.notFull);
        // Compute physical line; read the tile from backend (replace with your IO)
        let line = physLine(blockBase, logicalAddr, sr_u, sc_u, r, c, transposed);

        // TODO: replace this fake read with storage read:
        // let mt <- io.readTileAt(line);
        let mt = tagged Valid mkHelloIOTile();

        if (mt matches tagged Valid .tile) begin
            let st = stopFor(r, c, sr_u, sc_u);

            out.enq(ChannelMessage {
                body: tagged Tag_Data tuple2(tagged Tag_Tile tile, st)
            });
            activityWire <= True;

            // advance (row-major over the block)
            if (c + 1 < sc_u) begin
                c <= c + 1;
            end else begin
                c <= 0;
                if (r + 1 < sr_u) begin
                    r <= r + 1;
                end else begin
                    // finished this logical address
                    haveReq <= False;
                end
            end
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
        if (allocated && opened) begin
            // r.close();
            opened <= False;
        end

        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AR_Random .x) begin
            output_idx   <= x.output_idx;
            addr_in_idx  <= x.addr_in_idx;
            transposed   <= x.transposed;
            base_addr    <= x.base_addr;
            file_path_id <= x.file_path_id;
            scale_row    <= x.scale_row;
            scale_col    <= x.scale_col;

            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AR_Random .x) begin
                haveReq <= True;
                r <= x.r;
                c <= x.c;
            end else begin
                // state default
                r <= 0;
                c <= 0;
                haveReq <= False;
            end
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin
            state = tagged Valid tagged Tag_AR_Random AR_RandState { r: r, c: c };
        end
        return state;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== Linear Writer ==================
module mkAW_Linear#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Reg#(SelectedIOUnit) selected_io_unit
)(ReconfigurableIOUnitChild_IFC#(AW_LinearCfg, AW_LinearState));

    let allocated = selected_io_unit == AW_Linear_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);

    // --- cfg regs (unchanged API) ---
    Reg#(PortID)                    input_idx     <- mkReg(0);
    Reg#(Vector#(8, UInt#(32)))     tensor_shape  <- mkReg(replicate(0));
    Reg#(Int#(32))                  file_path_id  <- mkReg(0);

    // --- local state ---
    Reg#(Bool)                      opened        <- mkReg(False);
    Reg#(Bool)                      metaReady     <- mkReg(False);
    Reg#(Bool)                      doneWriting   <- mkReg(False);

    Reg#(UInt#(32))                 totalNeeded   <- mkReg(0);
    Reg#(UInt#(32))                 seen          <- mkReg(0);
    Reg#(Bool) append_mode <- mkReg(False);         // desired open mode for next init

    Reg#(File)                      fh            <- mkRegU();

    // ---- helpers ----
    function UInt#(32) prodActive(Vector#(8, UInt#(32)) ts);
        UInt#(32) p = 1;
        for (Integer d=0; d<8; d=d+1) begin
        if (ts[d] != 0) p = p * ts[d];
        end
        return p;
    endfunction

    // ---- open once ----
    rule init (!opened && allocated);
        String mode = append_mode ? "a" : "w";
        let f <- $fopen(pathForId(file_path_id), mode);
        if (f == InvalidFile) $fatal(1, "AW_Linear: open %0s failed", pathForId(file_path_id));
        fh         <= f;
        opened     <= True;
        doneWriting<= False;
        metaReady  <= False;
    endrule

    // ---- derive extent/active/total from tensor_shape ----
    rule derive_meta (opened && !metaReady);
        Vector#(8, UInt#(32)) ext = replicate(1);
        Vector#(8, Bool)      act = replicate(False);
        for (Integer d=0; d<8; d=d+1) begin
            let t = tensor_shape[d];
            act[d] = (t != 0);
            ext[d] = (t != 0) ? t : 1;
        end
        totalNeeded<= prodActive(tensor_shape);
        metaReady  <= True;
    endrule

    // ---- consume exactly totalNeeded tiles; write one line per tile ----
    rule run (allocated && opened && metaReady && !doneWriting);
        let m = ins[input_idx].first;
        if (m.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Tile .tile) begin
            $fdisplay(fh, "%064h", tile);        // write 256b as hex, 1 line
            ins[input_idx].deq;
            seen <= seen + 1;
            activityWire <= True;

            if (seen + 1 == totalNeeded) begin
                $fclose(fh);
                doneWriting <= True;
                $display("AW_Linear: wrote %0d tiles", totalNeeded);
            end
        end else begin
            // drop non-data safely
            ins[input_idx].deq;
            activityWire <= True;
        end
    endrule

    // ---- allocate (leave signature untouched) ----
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
        if (allocated && opened) begin
            // best-effort close on reconfig
            $fclose(fh);
            opened <= False;
        end

        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AW_Linear .x) begin
            input_idx     <= x.input_idx;
            tensor_shape  <= x.tensor_shape;
            file_path_id  <= x.file_path_id;

            // no state import/export for this simple writer
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AW_Linear .x) begin
                // state default
                seen <= x.seen;
                append_mode <= True;
            end else begin
                // state default
                metaReady <= False;
                seen <= 0;
                append_mode <= False;
            end
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_AW_Linear AW_LinearState {seen: seen};
        end
        return state;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== Random Writer (pulse-gated, stride-aware) ==================
module mkAW_Random#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Reg#(SelectedIOUnit) selected_io_unit
)(ReconfigurableIOUnitChild_IFC#(AW_RandCfg, AW_RandState));

    let allocated = selected_io_unit == AW_Random_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);

    // --- cfg regs (unchanged API) ---
    Reg#(PortID)                    input_data_idx     <- mkReg(0);
    Reg#(PortID)                    input_addr_idx     <- mkReg(0);
    Reg#(Vector#(8, UInt#(32)))     tensor_shape  <- mkReg(replicate(0));
    Reg#(Int#(32))                  base_addr      <- mkReg(0);
    Reg#(Int#(32))                  file_path_id  <- mkReg(0);
    Reg#(Int#(32))                  scale_row     <- mkReg(0);
    Reg#(Int#(32))                  scale_col     <- mkReg(0);

    // --- local state ---
    Reg#(Bool)                      opened        <- mkReg(False);
    Reg#(Bool)                      metaReady     <- mkReg(False);
    Reg#(Bool)                      doneWriting   <- mkReg(False);

    Reg#(UInt#(32))                 totalNeeded   <- mkReg(0);
    Reg#(UInt#(32))                 seen          <- mkReg(0);
    // per-address block state
    Reg#(Bool)      haveAddr  <- mkReg(False);
    Reg#(UInt#(32))       curAddr   <- mkReg(0);
    Reg#(UInt#(32))    sr_u      <- mkReg(0);
    Reg#(UInt#(32))    sc_u      <- mkReg(0);
    Reg#(UInt#(32)) blkTiles  <- mkReg(0);     // sr * sc
    Reg#(UInt#(32)) blkCount  <- mkReg(0);     // tiles consumed for current address
    Reg#(Bool) append_mode    <- mkReg(False);         // desired open mode for next init
    Reg#(File) fh             <- mkRegU();

    // ---- helpers ----
    function UInt#(32) prodActive(Vector#(8, UInt#(32)) ts);
        UInt#(32) p = 1;
        for (Integer d=0; d<8; d=d+1) begin
            if (ts[d] != 0) p = p * ts[d];
        end
        return p;
    endfunction

    function UInt#(32) toU32(Int#(32) x); return unpack(pack(x)); endfunction

    // ---- open once ----
    rule init (!opened && allocated);
        String mode = append_mode ? "a" : "w";
        let f <- $fopen(pathForId(file_path_id), mode);
        if (f == InvalidFile) $fatal(1, "AW_Random: open %0s failed", pathForId(file_path_id));
        fh         <= f;
        opened     <= True;
        doneWriting<= False;
        metaReady  <= False;
        haveAddr   <= False;
    endrule

    // ---- derive extent/active/total from tensor_shape ----
    rule derive_meta (opened && !metaReady);
        let logicalTiles = prodActive(tensor_shape);
        let sr = toU32(scale_row);
        let sc = toU32(scale_col);
        sr_u      <= sr;
        sc_u      <= sc;
        blkTiles    <= sr * sc;
        totalNeeded <= logicalTiles * (sr * sc);
        metaReady   <= True;
        activityWire <= True;
    endrule

    // ---- latch next logical address (starts a new block) ----
    rule recv_addr (allocated && opened && metaReady && !doneWriting && !haveAddr);
        let m = ins[input_addr_idx].first;
        if (m.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Scalar .addr) begin
            // address is only a delimiter here; data tiles are already physical
            curAddr  <= unpack(zeroExtend(pack(addr)));
            haveAddr <= True;
            blkCount <= 0;
        end
        ins[input_addr_idx].deq;
        activityWire <= True;
    endrule

    // ---- consume tiles for current block; write one full tile per line ----
    rule write_block_tile (allocated && opened && metaReady && !doneWriting && haveAddr);
        let m = ins[input_data_idx].first;
        if (m.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Tile .tile) begin
            let row  = blkCount / sc_u;
            let col  = blkCount % sc_u;

            let base_u   = toU32(base_addr);
            UInt#(32) addr_u   = curAddr;
            let line     = base_u + (addr_u * blkTiles) + (row * sc_u) + col;
            $display("AW_Random: addr=%0d row=%0d col=%0d -> line=%0d", addr_u, row, col, line);
            // write entire tile as one line
            $fwrite(fh, "%h\n", tile);

            ins[input_data_idx].deq;
            seen     <= seen + 1;
            blkCount <= blkCount + 1;
            activityWire <= True;

            if (blkCount + 1 == blkTiles) begin
                haveAddr <= False;   // finished this address's block
            end

            if (seen + 1 == totalNeeded) begin
                $fclose(fh);
                doneWriting <= True;
                $display("AW_Random: wrote %0d tiles (blocks of %0d)", totalNeeded, blkTiles);
            end
        end else begin
            // drop non-tile safely
            ins[input_data_idx].deq;
            activityWire <= True;
        end
    endrule

    // ---- allocate ----
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
        if (allocated && opened) begin
            $fclose(fh);
            opened <= False;
        end

        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AW_Random .x) begin
            input_data_idx <= x.input_data_idx;
            input_addr_idx <= x.input_addr_idx;
            tensor_shape  <= x.tensor_shape;
            base_addr      <= x.base_addr;
            file_path_id  <= x.file_path_id;
            scale_row     <= x.scale_row;
            scale_col     <= x.scale_col;

            // no state import/export for this simple writer
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AW_Random .x) begin
                // state default
                seen <= x.seen;
                curAddr <= x.curAddr;
                haveAddr <= True;
                append_mode <= True;
            end else begin
                // state default
                metaReady <= False;
                seen <= 0;
                append_mode <= False;
                haveAddr <= False;
            end
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_AW_Random AW_RandState {seen: seen, curAddr: curAddr};
        end
        return state;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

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