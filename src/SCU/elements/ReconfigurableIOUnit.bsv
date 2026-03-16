import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import PreemptionTable::*;
import ConfigReg::*;
import IOHelper::*;
import SelectGenHelper::*;
import MetaDataGenHelper::*;
import Configs::*;
import Transpose_tile::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLEIOUNIT
`define DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(args) if (False) $display args
`endif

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
interface AR_Linear;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Action set_state(ReconfigurableIOUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

// ================== Reader mode children (stubs) ==================
(* synthesize *)
module mkAR_Linear#(
    Bit#(4) stage_position
    ) (AR_Linear);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    // config parameters
    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) out_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) stride <- mkReg(replicate(0));
    Reg#(Vector#(8, Bool)) ragged <- mkReg(replicate(False));
    Reg#(Bool) transposed <- mkReg(False);
    Reg#(Int#(32)) file_path_id <- mkReg(0);
    Reg#(GlobalPortID) id <- mkRegU;

    Reg#(Bool) opened      <- mkReg(False);
    Reg#(Bool) metaReady   <- mkReg(False);
    Reg#(Bool) doneReading <- mkReg(False);
    Reg#(UInt#(32)) tile_counter <- mkReg(0);

    Reg#(Vector#(8, UInt#(32))) extent <- mkReg(replicate(1));  // per-dim iteration count
    Reg#(Vector#(8, Bool))      activeReg <- mkReg(replicate(False));
    Reg#(Vector#(8, UInt#(32))) idxV   <- mkReg(replicate(0));  // current indices
    Reg#(UInt#(4))              lastDim <- mkReg(0);            // 1..8 = highest active dim+1

    Wire#(Maybe#(Vector#(8, UInt#(32)))) nextIdxStaged <- mkDWire(tagged Invalid);
    Wire#(Maybe#(Bool)) doneStaged <- mkDWire(tagged Invalid);

    // ---- helpers ----
    // PyTorch order: dim 0 is outermost (slowest-changing)
    function UInt#(32) addrOf(UInt#(32) base, Vector#(8, UInt#(32)) strideV, Vector#(8, UInt#(32)) iV);
        UInt#(32) a = base;
        for (Integer d = 0; d < 8; d = d + 1) a = a + iV[d] * strideV[d];
        return a;
    endfunction

    function StopToken stopOf(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV, Vector#(8, Bool) raggedV);
        StopToken st = 0;
        Bool carry = True;  // pretend we add +1 to innermost dim (7) after this emit
        UInt#(4) activeDimsSeen = 0;  // count active dims from innermost
        // PyTorch order: iterate from innermost (7) to outermost (0)
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d]) begin
                activeDimsSeen = activeDimsSeen + 1;
                // ragged: if outer dim d-1 is ragged, cap this dim's extent
                UInt#(32) effExt = extV[d];
                if (d > 0) begin
                    if (raggedV[d-1]) effExt = min(effExt, iV[d-1] + 1);
                end
                Bool end_d = (iV[d] + 1 == effExt);
                if (carry && end_d) st = unpack(zeroExtend(pack(activeDimsSeen)));
                carry = carry && end_d;
            end
        end
        return st;
    endfunction

    function Vector#(8, UInt#(32)) bump(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV, Vector#(8, Bool) raggedV);
        Vector#(8, UInt#(32)) o = iV;
        Bool carry = True;
        // PyTorch order: bump innermost (7) first, carry to outermost (0)
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d] && carry) begin
                // ragged: if outer dim d-1 is ragged, cap this dim's extent
                UInt#(32) effExt = extV[d];
                if (d > 0) begin
                    if (raggedV[d-1]) effExt = min(effExt, o[d-1] + 1);
                end
                if (o[d] + 1 < effExt) begin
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
    rule init (!opened && configured == CONFIGURED && !reconfiguring);
        doneReading <= False;
        opened <= True;
        tile_counter <= 0;
    endrule

    rule derive_meta (opened && !metaReady && configured == CONFIGURED && !reconfiguring);
        Vector#(8, UInt#(32)) ext = replicate(1);
        Vector#(8, Bool)      act = replicate(False);
        UInt#(4)              ld  = 0;

        for (Integer d = 0; d < 8; d = d + 1) begin
            let osh = out_shape[d];
            Bool a = (osh != 0);
            act[d] = a;
            ext[d] = (osh != 0) ? osh : 1;
            if (a) ld = ld + 1;
        end

        idxV     <= replicate(0);
        extent   <= ext;
        activeReg <= act;
        lastDim  <= ld;
        metaReady <= True;
    endrule

    // ---- main walker: generic 8-D (dim 7 fastest, PyTorch order) ----
    rule run (configured == CONFIGURED && opened && metaReady && !doneReading && !reconfiguring);
        let base_addr = 0; // TODO: if we ever want base addr
        let addr = addrOf(base_addr, stride, idxV);

        // TODO this is where we'd plug into ramulator or other timing sim. Note that we'll use addr * Tile size.

        Tile inc_tile = zeroExtend(pack(tile_counter));
        let mt = tagged Valid inc_tile;
        if (mt matches tagged Valid .tile) begin
            let st = stopOf(idxV, extent, activeReg, ragged);

            let t = transposed ? transpose_tile(tile) : tile;

            // Generate Tag_Inner message with appropriate stage
            
            // finish if we just ended highest active dim
            // Also check if we're at the final position (all dims at max-1)
            Bool atFinalPos = True;
            for (Integer d = 0; d < 8; d = d + 1) begin
                if (activeReg[d]) begin
                    UInt#(32) effExt = extent[d];
                    if (d > 0) begin
                        if (ragged[d-1]) effExt = min(effExt, idxV[d-1] + 1);
                    end
                    atFinalPos = atFinalPos && (idxV[d] + 1 == effExt);
                end
            end

            Bool willBeDone = ((st == unpack(zeroExtend(pack(lastDim))) && lastDim != 0) || atFinalPos);
            EndToken end_token = willBeDone ? 1 : 0;
            
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, unpack(zeroExtend(stage_position)) + 1, end_token),
                id: id
            };

            if (willBeDone) begin
                doneStaged <= tagged Valid True;
            end
            else begin
                let nextIdxV = bump(idxV, extent, activeReg, ragged);
                // Safety check: if bump wrapped around (all indices back to 0), we should stop
                Bool wrappedAround = True;
                for (Integer d = 0; d < 8; d = d + 1) begin
                    if (activeReg[d]) begin
                        wrappedAround = wrappedAround && (nextIdxV[d] == 0);
                    end
                end
                // Only update if we didn't wrap around, otherwise stop
                if (!wrappedAround) begin
                    nextIdxStaged <= tagged Valid nextIdxV;
                end else begin
                    doneStaged <= tagged Valid True;
                end
            end
        end
    endrule

    interface SendCommit send_data;
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod

        method Action ack();
            if (nextIdxStaged matches tagged Valid .v) begin
                idxV <= v;
            end
            if (doneStaged matches tagged Valid .v) begin
                doneReading <= v;
            end
            tile_counter <= tile_counter + 1;
            activityWire <= True;
        endmethod
    endinterface

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        if (configured == CONFIGURED && opened) begin
            // r.close();
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AR_Linear .x) begin
            tensor_shape <= x.tensor_shape;
            out_shape <= x.out_shape;
            stride <= x.stride;
            transposed <= x.transposed;
            file_path_id <= x.file_path_id;
            ragged <= x.ragged;
            metaReady <= False;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin
            // Reset state when config doesn't match (deallocated)
            metaReady <= False;
            configured <= NOT_SELECTED;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_AR_Linear AR_LinearState { idxV: idxV, extent: extent, activeReg: activeReg, lastDim: lastDim };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_AR_Linear .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            idxV <= s.idxV;
            extent <= s.extent;
            activeReg <= s.activeReg;
            lastDim <= s.lastDim;
            metaReady <= True;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            metaReady <= False;
            idxV <= replicate(0);
            extent <= replicate(1);
            activeReg <= replicate(False);
            lastDim <= 0;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

interface AR_Dynamic;
    interface RecvCommit#(ChannelMessageBits) recv_pulse;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Action set_state(ReconfigurableIOUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

// (* synthesize *)
module mkAR_Dynamic#(
    Bit#(4) stage_position
    )(AR_Dynamic);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    Wire#(ChannelMessage) recv_msg <- mkWire;
    PulseWire recv_pulse_accepted <- mkPulseWire;
    Wire#(Maybe#(ChannelMessage)) data_out <- mkDWire(tagged Invalid);

    Reg#(GlobalPortID) id <- mkRegU;

    // ---------- Config regs ----------
    Reg#(Vector#(8, UInt#(32)))     tensor_shape  <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32)))     out_shape     <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32)))     stride        <- mkReg(replicate(0));
    Reg#(Bool)                      transposed    <- mkReg(False);
    Reg#(Int#(32))                  file_path_id  <- mkReg(0);

    // ---------- Walker state ----------
    Reg#(Bool)                      opened        <- mkReg(False);
    Reg#(Bool)                      metaReady     <- mkReg(False);
    Reg#(Bool)                      doneReading   <- mkReg(False);

    Reg#(Vector#(8, UInt#(32)))     extent        <- mkReg(replicate(1));
    Reg#(Vector#(8, Bool))          activeReg     <- mkReg(replicate(False));
    Reg#(Vector#(8, UInt#(32)))     idxV          <- mkReg(replicate(0));
    Reg#(UInt#(4))                  lastDim       <- mkReg(0);

    // NEW: explicit tile counting
    Reg#(UInt#(32))                 totalTiles    <- mkReg(0);
    Reg#(UInt#(32))                 emitted       <- mkReg(0);

    // ---------- Helpers ----------
    // PyTorch order: dim 0 outermost, dim 7 innermost
    function UInt#(32) addrOf(UInt#(32) base,
                              Vector#(8, UInt#(32)) strideV,
                              Vector#(8, UInt#(32)) iV);
        UInt#(32) a = base;
        for (Integer d = 0; d < 8; d = d + 1) begin
            a = a + iV[d] * strideV[d];
        end
        return a;
    endfunction

    // StopToken = how many innermost active dims roll over when we increment dim 7
    function StopToken stopOf(Vector#(8, UInt#(32)) iV,
                              Vector#(8, UInt#(32)) extV,
                              Vector#(8, Bool)      actV,
                              Vector#(8, Bool)      raggedV);
        StopToken st = 0;
        Bool      carry = True;
        UInt#(4)  activeDimsSeen = 0;

        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d]) begin
                activeDimsSeen = activeDimsSeen + 1;
                UInt#(32) effExt = extV[d];
                if (d > 0) begin
                    if (raggedV[d-1]) effExt = min(effExt, iV[d-1] + 1);
                end
                Bool end_d = (iV[d] + 1 == effExt);
                if (carry && end_d) st = unpack(zeroExtend(pack(activeDimsSeen)));
                carry = carry && end_d;
            end
        end
        return st;
    endfunction

    // N-D counter in PyTorch order: dim 7 fastest
    function Vector#(8, UInt#(32)) bump(Vector#(8, UInt#(32)) iV,
                                        Vector#(8, UInt#(32)) extV,
                                        Vector#(8, Bool)      actV,
                                        Vector#(8, Bool)      raggedV);
        Vector#(8, UInt#(32)) o = iV;
        Bool carry = True;
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d] && carry) begin
                UInt#(32) effExt = extV[d];
                if (d > 0) begin
                    if (raggedV[d-1]) effExt = min(effExt, o[d-1] + 1);
                end
                if (o[d] + 1 < effExt) begin
                    o[d]  = o[d] + 1;
                    carry = False;
                end
                else begin
                    o[d]  = 0;
                end
            end
        end
        return o;
    endfunction

    // ---------- Open / meta ----------
    rule init (!opened && configured == CONFIGURED && !reconfiguring);
        opened      <= True;
        doneReading <= False;
    endrule

    rule derive_meta (opened && !metaReady && !reconfiguring);
        Vector#(8, UInt#(32)) ext = replicate(1);
        Vector#(8, Bool)      act = replicate(False);
        UInt#(4)              ld  = 0;
        UInt#(32)             tot = 1;

        for (Integer d = 0; d < 8; d = d + 1) begin
            let osh = out_shape[d];
            Bool a = (osh != 0);
            act[d] = a;
            ext[d] = (osh != 0) ? osh : 1;
            if (a) begin
                ld  = ld + 1;
                tot = tot * ext[d];
            end
        end

        idxV       <= replicate(0);
        extent     <= ext;
        activeReg  <= act;
        lastDim    <= ld;
        totalTiles <= tot;
        emitted    <= 0;
        metaReady  <= True;

        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AR_Dyn derive_meta: ext=%v act=%v totalTiles=%0d lastDim=%0d",
                 ext, act, tot, ld));
    endrule

    // ---------- Main compute ----------
    rule compute (configured == CONFIGURED && opened && metaReady && !doneReading && !reconfiguring
                  &&& recv_msg.body matches tagged Tag_Inner .inner_tuple
                  &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position)));
        // Pulse-driven emit on pulse_in
        let base_addr = 0;
        let addr = addrOf(base_addr, stride, idxV);
        let mt = tagged Valid mkHelloIOTile(); // stubbed tile
        if (mt matches tagged Valid .tile) begin
            let st = stopOf(idxV, extent, activeReg, replicate(False));
            let t  = transposed ? transpose_tile(tile) : tile;
            let newEmitted = emitted + 1;
            Bool isLast = (newEmitted == totalTiles);
            EndToken end_token = isLast ? 1 : 0;

            data_out <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile t,
                                                st,
                                                unpack(zeroExtend(stage_position)) + 1,
                                                end_token),
                                                id: id
            };
        end
    endrule

    interface RecvCommit recv_pulse;
        method Action datain(ChannelMessageBits msg_bits);
            recv_msg <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return recv_pulse_accepted;
        endmethod
    endinterface 

    interface SendCommit send_data;
        method Action ack();
            emitted <= emitted + 1;
            let newEmitted = emitted + 1;
            Bool isLast = (newEmitted == totalTiles);
            let st = stopOf(idxV, extent, activeReg, replicate(False));

            `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AR_Dyn: emitted=%0d / %0d, idxV=%v, ST=%0d",
                        newEmitted, totalTiles, idxV, st));

            recv_pulse_accepted.send();
            activityWire <= True;

            if (isLast) begin
                doneReading <= True;
            end
            else begin
                let nextIdxV = bump(idxV, extent, activeReg, replicate(False));
                idxV <= nextIdxV;
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, data_out);
        endmethod
    endinterface

    // ---------- Methods ----------
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        doneReading <= False;
        metaReady   <= False;

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AR_Dynamic .x) begin
            tensor_shape <= x.tensor_shape;
            out_shape    <= x.out_shape;
            stride       <= x.stride;
            transposed   <= x.transposed;
            file_path_id <= x.file_path_id;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
        end else begin 
            configured <= NOT_SELECTED;
        end 

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_AR_Dynamic AR_DynState {
                idxV: idxV,
                extent: extent,
                activeReg: activeReg,
                lastDim: lastDim,
                totalTiles: totalTiles,
                emitted: emitted
            };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_AR_Dynamic .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            idxV      <= s.idxV;
            extent    <= s.extent;
            activeReg <= s.activeReg;
            lastDim   <= s.lastDim;
            totalTiles <= s.totalTiles;
            emitted   <= s.emitted;
            metaReady <= True;
            doneReading <= False;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            metaReady <= False;
            doneReading <= False;
            idxV <= replicate(0);
            extent <= replicate(1);
            activeReg <= replicate(False);
            lastDim <= 0;
            totalTiles <= 0;
            emitted <= 0;
            configured <= CONFIGURED;
        end 
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule



// ================== Random Reader (address-driven) ==================
interface AR_Random;
    interface RecvCommit#(ChannelMessageBits) recv_addr;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Action set_state(ReconfigurableIOUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

(* synthesize *)
module mkAR_Random#(
  Bit#(4) stage_position
  )(AR_Random);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire dequeue_addr <- mkPulseWire;

    Wire#(ChannelMessage) addr_in <- mkWire;
    Wire#(Maybe#(ChannelMessage)) data_out <- mkDWire(tagged Invalid);

    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    PulseWire send_ack <- mkPulseWire;

    // config parameters
    Reg#(Bool) transposed <- mkReg(False);
    Reg#(Int#(32)) base_addr <- mkReg(0);
    Reg#(Int#(32)) file_path_id <- mkReg(0);
    Reg#(Int#(32)) scale_row <- mkReg(0);
    Reg#(Int#(32)) scale_col <- mkReg(0);

    Reg#(Bool) opened      <- mkReg(False);
    Reg#(Bool) metaReady   <- mkReg(False);

    // Per-request (logical address) expansion state
    Reg#(Bool)      haveReq[3]     <- mkCReg(3, False);
    Reg#(Scalar) logicalAddr <- mkReg(0);
    Reg#(UInt#(32)) blockBase   <- mkReg(0);  // first physical line for this logical tile
    Reg#(UInt#(32)) sr_u        <- mkReg(0);  // scale_row (u32)
    Reg#(UInt#(32)) sc_u        <- mkReg(0);  // scale_col (u32)
    Reg#(UInt#(32)) blkTiles    <- mkReg(0);  // sr*sc
    Reg#(UInt#(32)) r[3]           <- mkCReg(3, 0);  // row in current block
    Reg#(UInt#(32)) c[3]           <- mkCReg(3, 0);  // col in current block
    Reg#(GlobalPortID) id <- mkRegU;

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
    rule init (!opened && configured == CONFIGURED && !reconfiguring);
        opened      <= True;
    endrule
    
    // one-time meta calc (just cache sr/sc/perBlock as u32)
    rule derive_meta (opened && !metaReady && !reconfiguring);
        let sr = toU32(scale_row);
        let sc = toU32(scale_col);
        sr_u      <= sr;
        sc_u      <= sc;
        blkTiles  <= sr * sc;
        metaReady <= True;
    endrule

    rule compute (configured == CONFIGURED && opened && metaReady && !reconfiguring);
        Bool any_activity = False;

        // Latch next logical address if we don't have a request
        if (!haveReq[0]
            &&& addr_in.body matches tagged Tag_Inner .inner_tuple
            &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Scalar .s) begin
                logicalAddr <= s;
                blockBase   <= toU32(base_addr);
                r[0] <= 0; c[0] <= 0;
                haveReq[0] <= True;
                dequeue_addr.send();
                any_activity = True;
            end
        end

        // Emit next tile for current request
        if (haveReq[0]) begin
            let line = physLine(blockBase, logicalAddr, sr_u, sc_u, r[0], c[0], transposed);
            let mt = tagged Valid mkHelloIOTile();
            if (mt matches tagged Valid .tile) begin
                let st = stopFor(r[0], c[0], sr_u, sc_u);
                Bool isLast = (c[0] + 1 == sc_u) && (r[0] + 1 == sr_u);
                EndToken end_token = isLast ? 1 : 0;
                data_out <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile, st, unpack(zeroExtend(stage_position)) + 1, end_token),
                    id: id
                };
                any_activity = True;
            end
        end

        if (any_activity) begin
            activityWire <= True;
        end
    endrule

    rule accept_ack if (send_ack && !reconfiguring);
        // advance (row-major over the block)
        if (c[1] + 1 < sc_u) begin
            c[1] <= c[1] + 1;
        end else begin
            c[1] <= 0;
            if (r[1] + 1 < sr_u) begin
                r[1] <= r[1] + 1;
            end else begin
                haveReq[1] <= False;
            end
        end
    endrule 

    interface RecvCommit recv_addr;
        method Action datain(ChannelMessageBits msg_bits);
            addr_in <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return dequeue_addr;
        endmethod
    endinterface

    interface SendCommit send_data;
        method Action ack();
            if (isValid(data_out)) begin
                send_ack.send();
            end
        endmethod 
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, data_out);
        endmethod
    endinterface

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        if (configured == CONFIGURED && opened) begin
            // r.close();
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AR_Random .x) begin
            transposed   <= x.transposed;
            base_addr    <= x.base_addr;
            file_path_id <= x.file_path_id;
            scale_row    <= x.scale_row;
            scale_col    <= x.scale_col;
            r[2] <= 0;
            c[2] <= 0;
            haveReq[2] <= False;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin
            // Reset state when config doesn't match (deallocated)
            r[2] <= 0;
            c[2] <= 0;
            haveReq[2] <= False;
            configured <= NOT_SELECTED;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_AR_Random AR_RandState { r: r[2], c: c[2] };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_AR_Random .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            r[2] <= s.r;
            c[2] <= s.c;
            haveReq[2] <= True;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            metaReady <= False;
            r[1] <= 0;
            c[1] <= 0;
            haveReq[2] <= False;
            sr_u <= 0;
            sc_u <= 0;
            blkTiles <= 0;
            configured <= CONFIGURED;
        end 
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

interface AW_Linear;
    interface RecvCommit#(ChannelMessageBits) recv_data;

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
    method Action set_state(ReconfigurableIOUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

// ================== Linear Writer ==================
(* synthesize *)
module mkAW_Linear#(
    Bit#(4) stage_position
)(AW_Linear);

    Wire#(ChannelMessage) data_in <- mkWire;   
    PulseWire input_used <- mkPulseWire;

    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    // --- cfg regs (unchanged API) ---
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
    rule init (!opened && configured == CONFIGURED && !reconfiguring);
        String mode = append_mode ? "a" : "w";
        let f <- $fopen(pathForId(file_path_id), mode);
        if (f == InvalidFile) $fatal(1, "AW_Linear: open %0s failed", pathForId(file_path_id));
        fh         <= f;
        opened     <= True;
        doneWriting<= False;
        metaReady  <= False;
    endrule

    // ---- derive extent/active/total from tensor_shape ----
    rule derive_meta (opened && !metaReady && !reconfiguring);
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
    rule compute (configured == CONFIGURED && opened && metaReady && !doneWriting && !reconfiguring);
        Vector#(NUM_INPUTS, Bool) dequeues = replicate(False);

        // Handle input for selected slot
        if (data_in.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Tile .tile) begin
                $fdisplay(fh, "%064h", tile);        // write 256b as hex, 1 line
                input_used.send();
                seen <= seen + 1;
                activityWire <= True;

                if (seen + 1 == totalNeeded) begin
                    $fclose(fh);
                    doneWriting <= True;
                    `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AW_Linear: wrote %0d tiles", totalNeeded));
                end
            end
        end

    endrule

    interface RecvCommit recv_data;
        method Action datain(ChannelMessageBits msg_bits);
            data_in <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return input_used;
        endmethod
    endinterface 

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (opened && configured == CONFIGURED) begin
            // best-effort close on reconfig
            $fclose(fh);
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AW_Linear .x) begin
            tensor_shape  <= x.tensor_shape;
            file_path_id  <= x.file_path_id;
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin
            // Reset state when config doesn't match (deallocated)
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            configured <= NOT_SELECTED;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (configured == CONFIGURED) begin 
            state = tagged Valid tagged Tag_AW_Linear AW_LinearState {seen: seen};
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_AW_Linear .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            seen <= s.seen;
            append_mode <= True;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== Random Writer (pulse-gated, stride-aware) ==================
interface AW_Random;
    interface RecvCommit#(ChannelMessageBits) recv_addr;
    interface RecvCommit#(ChannelMessageBits) recv_data;

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
    method Action set_state(ReconfigurableIOUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface 

(* synthesize *)
module mkAW_Random#(
    Bit#(4) stage_position
)(AW_Random);

    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    Wire#(ChannelMessage) data_in <- mkWire;
    Wire#(ChannelMessage) addr_in <- mkWire;
    PulseWire data_in_used <- mkPulseWire;
    PulseWire addr_in_used <- mkPulseWire;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    // --- cfg regs (unchanged API) ---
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
    Reg#(UInt#(32)) curAddr   <- mkReg(0);
    Reg#(UInt#(32)) sr_u      <- mkReg(0);
    Reg#(UInt#(32)) sc_u      <- mkReg(0);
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
    rule init (!opened && configured == CONFIGURED && !reconfiguring);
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
    rule derive_meta (opened && !metaReady && !reconfiguring);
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

    // Combined rule using edit-commit pattern
    rule run (configured == CONFIGURED && opened && metaReady && !doneWriting && !reconfiguring);
        Bool activity = False;

        // Latch next logical address if we don't have one
        if (!haveAddr) begin
            if (addr_in.body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                if (inner_data matches tagged Tag_Scalar .addr) begin
                    curAddr  <= unpack(zeroExtend(pack(addr)));
                    haveAddr <= True;
                    blkCount <= 0;
                    addr_in_used.send();
                    activity = True;
                end
            end
        end

        // Consume tiles for current block
        else if (haveAddr) begin
            if (data_in.body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                if (inner_data matches tagged Tag_Tile .tile) begin
                    let row  = blkCount / sc_u;
                    let col  = blkCount % sc_u;

                    let base_u   = toU32(base_addr);
                    UInt#(32) addr_u   = curAddr;
                    let line     = base_u + (addr_u * blkTiles) + (row * sc_u) + col;
                    `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AW_Random: addr=%0d row=%0d col=%0d -> line=%0d", addr_u, row, col, line));
                    $fwrite(fh, "%h\n", tile);

                    data_in_used.send();
                    seen     <= seen + 1;
                    blkCount <= blkCount + 1;
                    activity = True;

                    if (blkCount + 1 == blkTiles) begin
                        haveAddr <= False;
                    end

                    if (seen + 1 == totalNeeded) begin
                        $fclose(fh);
                        doneWriting <= True;
                        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AW_Random: wrote %0d tiles (blocks of %0d)", totalNeeded, blkTiles));
                    end
                end
            end else begin
                // drop non-matching messages safely
                data_in_used.send();
                activity = True;
            end
        end
        activityWire <= activity;
    endrule

    interface RecvCommit recv_data;
        method Action datain(ChannelMessageBits msg_bits);
            data_in <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return data_in_used;
        endmethod
    endinterface

    interface RecvCommit recv_addr;
        method Action datain(ChannelMessageBits msg_bits);
            addr_in <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return addr_in_used;
        endmethod
    endinterface

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (configured == CONFIGURED && opened) begin
            $fclose(fh);
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AW_Random .x) begin
            tensor_shape  <= x.tensor_shape;
            base_addr      <= x.base_addr;
            file_path_id  <= x.file_path_id;
            scale_row     <= x.scale_row;
            scale_col     <= x.scale_col;
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            haveAddr <= False;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin
            // Reset state when config doesn't match (deallocated)
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            haveAddr <= False;
            configured <= NOT_SELECTED;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_AW_Random AW_RandState {seen: seen, curAddr: curAddr};
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_AW_Random .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            seen <= s.seen;
            curAddr <= s.curAddr;
            haveAddr <= True;
            append_mode <= True;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        metaReady <= False;
        seen <= 0;
        haveAddr <= False;
        append_mode <= False;
        blkCount <= 0;
        sr_u <= 0;
        sc_u <= 0;
        blkTiles <= 0;
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== SelectGen child (stub) ==================

interface SelectGen;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Action set_state(ReconfigurableIOUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

// TODO: Tensor shape affects stop tokens in theory! If we have more than just a Batch dim. 
(* synthesize *)
module mkSelectGen#(
    Bit#(4) stage_position
  )(SelectGen); // changed IFC to match MetaDataGen

    PulseWire reconfiguring <- mkPulseWire;
    Wire#(Bool) activityWire <- mkDWire(False);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Int#(32))  file_path_id <- mkReg(0);

    Wire#(Maybe#(Int#(32))) nextIdxStaged <- mkDWire(tagged Invalid);
    Reg#(Int#(32)) nextIdx <- mkReg(0);
    Reg#(Bool) opened <- mkReg(False);
    Reg#(GlobalPortID) id <- mkRegU;

    // file-backed selector reader
    SelectGenReader r <- mkSelectGenReader();

    rule kick_open (!opened && !reconfiguring && configured == CONFIGURED);
        r.open(pathForId(file_path_id));
        // Don't reset nextIdx here - it should be set by set_new_config or set_state
        opened <= True;
        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("SELECTGEN: opened selector file id=%0d, resuming at nextIdx=%0d", file_path_id, nextIdx));
    endrule

    // read once, emit once
    rule stream (opened && r.ready() && nextIdx < 64 && !reconfiguring && configured == CONFIGURED);
        let sel128 <- r.read(nextIdx);
        Bit#(256) tile = zeroExtend(pack(sel128));
        StopToken st = (nextIdx == 63) ? 4 : 3;
        EndToken end_token = (nextIdx == 63) ? 1 : 0;
        output_message <= tagged Valid ChannelMessage { 
            body: tagged Tag_Inner tuple4(tagged Tag_Tile tile, st, unpack(zeroExtend(stage_position)) + 1, end_token),
            id: id
        };
        nextIdxStaged <= tagged Valid (nextIdx + 1);
    endrule

    rule close_when_done (opened && nextIdx == 64 && !reconfiguring && configured == CONFIGURED);
        r.close();
        opened <= False;
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        if (opened && configured == CONFIGURED) begin
            r.close();
            opened <= False;
        end

        ConfiguredState new_state = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_SelectGen .x) begin
            tensor_shape <= x.tensor_shape;
            file_path_id <= x.file_path_id;
            // Initialize nextIdx to 0 for new configuration (will be overwritten by set_state if restoring)
            nextIdx <= 0;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
            new_state = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= new_state;

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_SelectGen SelectGenState{ nextIdx: nextIdx };
        end
        return state;
    endmethod

    interface SendCommit send;
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod

        method Action ack();
            if (nextIdxStaged matches tagged Valid .v) begin
                nextIdx <= v;
                activityWire <= True;
            end
        endmethod
    endinterface

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_SelectGen .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            nextIdx <= s.nextIdx;
            configured <= CONFIGURED;
        end
    endmethod
    
    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            nextIdx <= 0;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire || r.active();
    endmethod
endmodule

// ================== MetaDataGen child (stub) ==================

// TODO: Tensor shape affects stop tokens in theory! If we have more than just a Batch dim. 
interface MetaDataGen;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Action set_state(ReconfigurableIOUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

(* synthesize *)
module mkMetaDataGen#(
    Bit#(4) stage_position
  )(MetaDataGen);

    PulseWire reconfiguring <- mkPulseWire;
    Wire#(Bool) activityWire <- mkDWire(False);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Int#(32))  file_path_id <- mkReg(0);

    Wire#(Maybe#(Int#(32))) nextIdxStaged <- mkDWire(tagged Invalid);
    Reg#(Int#(32)) nextIdx <- mkReg(0);
    Reg#(Bool) opened <- mkReg(False);
    Reg#(GlobalPortID) id <- mkRegU;

    // file-backed metadata reader
    MetaDataGenReader r <- mkMetaDataGenReader();

    rule kick_open (!opened && !reconfiguring && configured == CONFIGURED);
        r.open(pathForId(file_path_id));
        // Don't reset nextIdx here - it should be set by set_new_config or set_state
        opened <= True;
        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("METADATAGEN: opened metadata file id=%0d, resuming at nextIdx=%0d", file_path_id, nextIdx));
    endrule

    // read once, emit once
    rule stream (opened && r.ready() && nextIdx < 64 && !reconfiguring && configured == CONFIGURED);
        let sel128 <- r.read(nextIdx);
        Bit#(256) tile = zeroExtend(pack(sel128));
        StopToken st = (nextIdx == 63) ? 4 : 3;
        EndToken end_token = (nextIdx == 63) ? 1 : 0;
        output_message <= tagged Valid ChannelMessage { 
            body: tagged Tag_Inner tuple4(tagged Tag_Tile tile, st, unpack(zeroExtend(stage_position)) + 1, end_token),
            id: id
        };
        nextIdxStaged <= tagged Valid (nextIdx + 1);
    endrule

    rule close_when_done (opened && nextIdx == 64 && !reconfiguring && configured == CONFIGURED);
        r.close();
        opened <= False;
    endrule
    
    interface SendCommit send;
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod

        method Action ack();
            activityWire <= True;
            if (nextIdxStaged matches tagged Valid .v) begin
                nextIdx <= v;
            end
        endmethod
    endinterface 

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        if (configured == CONFIGURED && opened) begin
            r.close();
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_MetaDataGen .x) begin
            tensor_shape <= x.tensor_shape;
            file_path_id <= x.file_path_id;
            nextIdx <= 0;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
        end else begin
            // Reset state when config doesn't match (deallocated)
            nextIdx <= 0;
            configured <= NOT_SELECTED;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_MetaDataGen MetaDataGenState{ nextIdx: nextIdx };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_MetaDataGen .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            nextIdx <= s.nextIdx;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            nextIdx <= 0;
            configured <= CONFIGURED;
        end 
    endmethod

    method Bool active();
        return activityWire || r.active();
    endmethod
endmodule

function SelectedIOUnit get_selected_io(Maybe#(ReconfigurableIOUnitConfig) cfg);
    if (cfg matches tagged Valid .v) begin 
        case (v) matches
            tagged Tag_AR_Linear .x: return AR_Linear_Selected;
            tagged Tag_AR_Dynamic .x: return AR_Dynamic_Selected;
            tagged Tag_AR_Random .x: return AR_Random_Selected;
            tagged Tag_AW_Linear .x: return AW_Linear_Selected;
            tagged Tag_AW_Random .x: return AW_Random_Selected;
            tagged Tag_SelectGen .x: return SelectGen_Selected;
            tagged Tag_MetaDataGen .x: return MetaDataGen_Selected;
        endcase
    end else begin 
        return None_Selected;
    end
endfunction 

// ================== Top-level wrapper ==================
interface ReconfigurableIOUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
    method Action set_state(Maybe#(ReconfigurableIOUnitState) st);
    method Action set_default_config();
    method Bool active();
endinterface

module mkReconfigurableIOUnit#(
Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) inputs,
Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs,
Reg#(Maybe#(GlobalPortID)) my_id,
Bit#(4) id
) (ReconfigurableIOUnit_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    let ar_linear <- mkAR_Linear(id);
    let ar_dynamic <- mkAR_Dynamic(id);
    let ar_random <- mkAR_Random(id);
    let aw_linear <- mkAW_Linear(id);
    let aw_random <- mkAW_Random(id);
    let select_gen <- mkSelectGen(id);
    let meta_data_gen <- mkMetaDataGen(id);

    Reg#(Vector#(NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_OUTPUTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    // (* no_implicit_conditions *)
    rule attach_inputs if (!reconfiguring);
        // 1. Demux the inputs
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) demuxed_inputs = replicate(tagged Invalid);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (input_selector[i] matches tagged Valid .v) begin
                if (inputs[v].notEmpty) begin
                    demuxed_inputs[i] = tagged Valid unpack(inputs[v].first);
                end
            end
        end

        // 2. Attach the demuxed inputs to the appropriate operators
        // Attach demuxed inputs to appropriate child units based on number of inputs and correct recv* interface

        // Units that take ONE input (single .recv interface)
        if (demuxed_inputs[0] matches tagged Valid .v) begin
            aw_linear.recv_data.datain(pack(v));
            aw_random.recv_addr.datain(pack(v));
            ar_dynamic.recv_pulse.datain(pack(v));
            ar_random.recv_addr.datain(pack(v));
        end
        if (demuxed_inputs[1] matches tagged Valid .v) begin
            aw_random.recv_data.datain(pack(v));
        end 
        // $display("Attached inputs");
    endrule 

    function findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessageBits, Action)) r = tagged Invalid;
        // Extended: Add all relevant multi-output units where appropriate per output i.
        // i == 0: ar_linear, ar_dynamic, ar_random, aw_linear, aw_random, select_gen, meta_data_gen
        if (i == 0) begin 
            if (ar_linear.send_data.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), ar_linear.send_data.ack);
            end
            else if (ar_dynamic.send_data.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), ar_dynamic.send_data.ack);
            end
            else if (ar_random.send_data.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), ar_random.send_data.ack);
            end
            else if (select_gen.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), select_gen.send.ack);
            end
            else if (meta_data_gen.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), meta_data_gen.send.ack);
            end
        end
        return r;
    endfunction


    function Bool notForUnit(Integer idx);
        // TODO: Do this for both inputs and outputs
        Bool r = True;
        // Check if idx appears as a value in input_selector
        ChannelMessage cm_idx = unpack(inputs[idx].first);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (
                input_selector[i] matches tagged Valid .v &&& 
                v == fromInteger(idx) 
                &&& inputs[idx].notEmpty 
                &&& cm_idx.body matches tagged Tag_Inner .inner_tuple 
                &&& isValid(my_id) 
                &&& cm_idx.id.sid == my_id.Valid.sid 
                &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))
                ) 
                begin
                r = False;
            end
        end
        return r;
    endfunction 

    // (* no_implicit_conditions *)
    rule enqueue_outputs if (!reconfiguring);
        // $display("Running enqueue_outputs");
        Vector#(NUM_PORTS, Maybe#(Tuple2#(ChannelMessageBits, Action))) unit_outputs_standard_order = genWith(findOutput);

        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) sel_inverse = replicate(tagged Invalid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (output_selector[i] matches tagged Valid .v) begin
                sel_inverse[v] = tagged Valid fromInteger(i);
            end
        end

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            Bool not_for_unit_i = notForUnit(i);
            ChannelMessage cm_i = unpack(inputs[i].first);
            if (inputs[i].notEmpty &&& not_for_unit_i &&& outputs[i].notFull &&&
                cm_i.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                let next_tuple = tuple4(inner_data, st, inner_count + 1, end_token);
                let to_enq = pack(ChannelMessage {
                    body: tagged Tag_Inner next_tuple,
                    id: cm_i.id
                });
                outputs[i].enq(to_enq);
                passed_through[i] <= True;
            end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_outputs_standard_order[v] matches tagged Valid {.out, .ack}) begin
                ack();
                outputs[i].enq(out);
            end else if (inputs[i].notEmpty &&& not_for_unit_i &&& outputs[i].notFull) begin
                $display("enqueue_outputs: inputs[%0d].notEmpty=%0d, notForUnit(%0d)=%0d, outputs[%0d].notFull=%0d", 
                         i, inputs[i].notEmpty, i, not_for_unit_i, i, outputs[i].notFull);
                outputs[i].enq(inputs[i].first);
                passed_through[i] <= True;
            end
        end 
    endrule 

    // (* no_implicit_conditions *)
    rule dequeue_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Bool) deq_from = replicate(False);

        // 1. Collect all dequeue signals
        deq_from[0] = 
            ar_dynamic.recv_pulse.accept || 
            ar_random.recv_addr.accept || 
            aw_linear.recv_data.accept || 
            aw_random.recv_addr.accept
            ;
        // Add deq_from[1] with second outputs of the units (if existent)
        // TODO: deq_from[1]
        deq_from[1] =
            aw_random.recv_data.accept
            ;

        // Combine passthrough dequeues with logical dequeue requests remapped
        // through input_selector so physical FIFOs are popped correctly.
        Vector#(NUM_PORTS, Bool) to_deq = replicate(False);

        // 2) operator dequeues mapped to physical inputs
        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
            if (input_selector[logical] matches tagged Valid .phys &&& deq_from[logical]) begin
                to_deq[phys] = True;
            end
        end

        // Execute dequeues
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if ((to_deq[i] || passed_through[i]) &&& inputs[i].notEmpty) begin
                inputs[i].deq;
            end
        end
        // $display("Dequeued inputs rule ran");
    endrule 


    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
        reconfiguring.send();
        
        if (cfg matches tagged Valid .v) begin 
            let {input_indices, output_indices} = decodeIOUnitIndices(v);
            input_selector <= input_indices;
            output_selector <= output_indices;
        end else begin 
            input_selector <= replicate(tagged Invalid);
            output_selector <= replicate(tagged Invalid);
        end 

        Vector#(7, Maybe#(ReconfigurableIOUnitState)) c_old;
        c_old[0] <- ar_linear.set_new_config(cfg, sid);
        c_old[1] <- ar_dynamic.set_new_config(cfg, sid);
        c_old[2] <- ar_random.set_new_config(cfg, sid);
        c_old[3] <- aw_linear.set_new_config(cfg);
        c_old[4] <- aw_random.set_new_config(cfg);
        c_old[5] <- select_gen.set_new_config(cfg, sid);
        c_old[6] <- meta_data_gen.set_new_config(cfg, sid);

        Maybe#(ReconfigurableIOUnitState) c_to_store = tagged Invalid;
        for (UInt#(32) i = 0; i < 7; i = i + 1) begin
            if (c_old[i] matches tagged Valid .c) begin
                c_to_store = c_old[i];
            end
        end

        return c_to_store;
    endmethod

    method Action set_state(Maybe#(ReconfigurableIOUnitState) st);
        reconfiguring.send();
        if (st matches tagged Valid .state) begin
            ar_linear.set_state(state);
            ar_dynamic.set_state(state);
            ar_random.set_state(state);
            aw_linear.set_state(state);
            aw_random.set_state(state);
            select_gen.set_state(state);
            meta_data_gen.set_state(state);
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        ar_linear.set_default_config();
        ar_dynamic.set_default_config();
        ar_random.set_default_config();
        aw_linear.set_default_config();
        aw_random.set_default_config();
        select_gen.set_default_config();
        meta_data_gen.set_default_config();
    endmethod

    method Bool active();
        return ar_linear.active() || ar_dynamic.active() || ar_random.active() || aw_linear.active() || aw_random.active() || select_gen.active() || meta_data_gen.active();
    endmethod
endmodule