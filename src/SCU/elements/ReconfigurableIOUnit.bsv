import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import PreemptionTable::*;
import Operation::*;
import ConfigReg::*;
import IOHelper::*;
import SelectGenHelper::*;
import MetaDataGenHelper::*;
import Configs::*;
import Transpose_tile::*;
import SpecialFIFOs::*;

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
interface ReconfigurableIOUnitChild_IFC#(type cfgT, type stateT);
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
    method Action set_state(ReconfigurableIOUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

// ================== Reader mode children (stubs) ==================
module mkAR_Linear#(
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, 
    Reg#(SelectedIOUnit) selected_io_unit,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (ReconfigurableIOUnitChild_IFC#(AR_LinearCfg, AR_LinearState));

    let allocated = selected_io_unit == AR_Linear_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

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
    // PyTorch order: dim 0 is outermost (slowest-changing)
    function UInt#(32) addrOf(UInt#(32) base, Vector#(8, UInt#(32)) strideV, Vector#(8, UInt#(32)) iV);
        UInt#(32) a = base;
        for (Integer d = 0; d < 8; d = d + 1) a = a + iV[d] * strideV[d];
        return a;
    endfunction

    function StopToken stopOf(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV);
        StopToken st = 0;
        Bool carry = True;  // pretend we add +1 to innermost dim (7) after this emit
        UInt#(4) activeDimsSeen = 0;  // count active dims from innermost
        // PyTorch order: iterate from innermost (7) to outermost (0)
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d]) begin
                activeDimsSeen = activeDimsSeen + 1;
                Bool end_d = (iV[d] + 1 == extV[d]);
                if (carry && end_d) st = unpack(zeroExtend(pack(activeDimsSeen)));
                carry = carry && end_d;
            end
        end
        return st;
    endfunction

    function Vector#(8, UInt#(32)) bump(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV);
        Vector#(8, UInt#(32)) o = iV;
        Bool carry = True;
        // PyTorch order: bump innermost (7) first, carry to outermost (0)
        for (Integer d = 7; d >= 0; d = d - 1) begin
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
    rule init (!opened && allocated && !reconfiguring);
        // io.open("");                 // your source open
        doneReading <= False;
        opened <= True;
    endrule

    // ---- derive extent/active/lastDim from tensor_shape/out_shape ----
    rule derive_meta (opened && !metaReady && !reconfiguring);
        Vector#(8, UInt#(32)) ext = extent;
        Vector#(8, Bool)      act = activeReg;
        UInt#(4)              ld  = 0;

        for (Integer d = 0; d < 8; d = d + 1) begin
            let osh = out_shape[d];
            let tsh = tensor_shape[d];
            Bool a = (osh != 0 || tsh != 0);
            act[d] = a;
            ext[d] = (osh != 0) ? osh : ((tsh != 0) ? tsh : 1);
            if (a) ld = ld + 1;  // Count total active dimensions
        end

        idxV     <= replicate(0);
        extent   <= ext;
        activeReg <= act;
        lastDim  <= ld;  // Total number of active dims = stop token when all complete
        metaReady <= True;
    endrule

    // ---- main walker: generic 8-D (dim 7 fastest, PyTorch order) ----
    rule run (allocated && opened && metaReady && !doneReading && out.notFull && !reconfiguring);
        let base_addr = 0; // TODO: if we ever want base addr
        let addr = addrOf(base_addr, stride, idxV);

        // TODO this is where we'd plug into ramulator or other timing sim. Note that we'll use addr * Tile size.

        // let mt <- io.readTileAt(addr); // Faking reading
        let mt = tagged Valid mkHelloIOTile();
        if (mt matches tagged Valid .tile) begin
            let st = stopOf(idxV, extent, activeReg);

            let t = transposed ? transpose_tile(tile) : tile;

            // Generate Tag_Inner message with appropriate stage
            GlobalPortID gen_id = isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_IO}, pid: 0};
            
            // finish if we just ended highest active dim
            // Also check if we're at the final position (all dims at max-1)
            Bool atFinalPos = True;
            for (Integer d = 0; d < 8; d = d + 1) begin
                if (activeReg[d]) begin
                    atFinalPos = atFinalPos && (idxV[d] + 1 == extent[d]);
                end
            end

            Bool willBeDone = ((st == unpack(zeroExtend(pack(lastDim))) && lastDim != 0) || atFinalPos);
            EndToken end_token = willBeDone ? 1 : 0;
            
            out.enq(ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, unpack(zeroExtend(stage_position)) + 1, end_token),
                id: gen_id
            });
            activityWire <= True;

            if (willBeDone) begin
                doneReading <= True;
            end
            else begin
                let nextIdxV = bump(idxV, extent, activeReg);
                // Safety check: if bump wrapped around (all indices back to 0), we should stop
                Bool wrappedAround = True;
                for (Integer d = 0; d < 8; d = d + 1) begin
                    if (activeReg[d]) begin
                        wrappedAround = wrappedAround && (nextIdxV[d] == 0);
                    end
                end
                // Only update if we didn't wrap around, otherwise stop
                if (!wrappedAround) begin
                    idxV <= nextIdxV;
                end else begin
                    doneReading <= True;
                end
            end
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (allocated && opened) begin
            // r.close();
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AR_Linear .x) begin
            output_idx <= x.output_idx;
            tensor_shape <= x.tensor_shape;
            out_shape <= x.out_shape;
            stride <= x.stride;
            transposed <= x.transposed;
            file_path_id <= x.file_path_id;
            metaReady <= False;
        end else begin
            // Reset state when config doesn't match (deallocated)
            metaReady <= False;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin
            state = tagged Valid tagged Tag_AR_Linear AR_LinearState { idxV: idxV, extent: extent, activeReg: activeReg, lastDim: lastDim };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_AR_Linear .s) begin
            idxV <= s.idxV;
            extent <= s.extent;
            activeReg <= s.activeReg;
            lastDim <= s.lastDim;
            metaReady <= True;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        metaReady <= False;
        idxV <= replicate(0);
        extent <= replicate(1);
        activeReg <= replicate(False);
        lastDim <= 0;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkAR_Dynamic#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, 
    Reg#(SelectedIOUnit) selected_io_unit,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
  )(ReconfigurableIOUnitChild_IFC#(AR_DynCfg, AR_DynState));

    let allocated = selected_io_unit == AR_Dynamic_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    // ---------- Config regs ----------
    Reg#(PortID)                    output_idx    <- mkReg(0);
    Reg#(PortID)                    pulse_in_idx  <- mkReg(0);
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
                              Vector#(8, Bool)      actV);
        StopToken st = 0;
        Bool      carry = True;
        UInt#(4)  activeDimsSeen = 0;

        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d]) begin
                activeDimsSeen = activeDimsSeen + 1;
                Bool end_d = (iV[d] + 1 == extV[d]);
                if (carry && end_d) st = unpack(zeroExtend(pack(activeDimsSeen)));
                carry = carry && end_d;
            end
        end
        return st;
    endfunction

    // N-D counter in PyTorch order: dim 7 fastest
    function Vector#(8, UInt#(32)) bump(Vector#(8, UInt#(32)) iV,
                                        Vector#(8, UInt#(32)) extV,
                                        Vector#(8, Bool)      actV);
        Vector#(8, UInt#(32)) o = iV;
        Bool carry = True;
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d] && carry) begin
                if (o[d] + 1 < extV[d]) begin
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
    rule init (!opened && allocated && !reconfiguring);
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
            let tsh = tensor_shape[d];
            Bool a = (osh != 0 || tsh != 0);
            act[d] = a;
            ext[d] = (osh != 0) ? osh : ((tsh != 0) ? tsh : 1);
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

    Wire#(Vector#(NUM_INPUTS, Bool)) input_used      <- mkDWire(replicate(False));
    Wire#(Vector#(NUM_OUTPUTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));

    // ---------- Main compute ----------
    rule compute (allocated && opened && metaReady && !doneReading && !reconfiguring);
        Vector#(NUM_INPUTS, Bool) dequeues = replicate(False);
        Vector#(NUM_OUTPUTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Bool any_activity = False;

        // Pulse-driven emit on pulse_in_idx -> output_idx
        if (ins[pulse_in_idx].notEmpty &&& outs[output_idx].notFull) begin
            let pulse_msg = ins[pulse_in_idx].first;
            if (pulse_msg.body matches tagged Tag_Inner .inner_tuple
                &&& isValid(my_id)
                &&& pulse_msg.id.sid == my_id.Valid.sid
                &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin

                let base_addr = 0;
                let addr = addrOf(base_addr, stride, idxV);
                let mt = tagged Valid mkHelloIOTile(); // stubbed tile
                if (mt matches tagged Valid .tile) begin
                    let st = stopOf(idxV, extent, activeReg);
                    let t  = transposed ? transpose_tile(tile) : tile;

                    GlobalPortID gen_id = isValid(my_id)
                        ? my_id.Valid
                        : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_IO}, pid: 0};

                    emitted <= emitted + 1;
                    let newEmitted = emitted + 1;
                    Bool isLast = (newEmitted == totalTiles);
                    EndToken end_token = isLast ? 1 : 0;

                    `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AR_Dyn: emitted=%0d / %0d, idxV=%v, ST=%0d",
                             newEmitted, totalTiles, idxV, st));

                    staging[output_idx] = tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile t,
                                                      st,
                                                      unpack(zeroExtend(stage_position)) + 1,
                                                      end_token),
                        id: gen_id
                    };

                    dequeues[pulse_in_idx] = True;
                    any_activity = True;

                    if (isLast) begin
                        doneReading <= True;
                    end
                    else begin
                        let nextIdxV = bump(idxV, extent, activeReg);
                        idxV <= nextIdxV;
                    end
                end
            end
        end

        // pass-through for other ports (unchanged pattern)
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_INPUTS)); i = i + 1) begin
            if (i != extend(pulse_in_idx) &&& ins[i].notEmpty) begin
                let imsg = ins[i].first;
                UInt#(32) out_port = i;
                if (out_port < fromInteger(valueOf(NUM_OUTPUTS)) &&& out_port != extend(output_idx)) begin
                if (imsg.body matches tagged Tag_Inner .inner_tuple
                    &&& isValid(my_id)
                    &&& imsg.id.sid == my_id.Valid.sid
                    &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    let {inner_data, st2, inner_count, end_token} = inner_tuple;
                    staging[out_port] = tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data,
                                                          st2,
                                                          unpack(zeroExtend(stage_position)) + 1,
                                                          end_token),
                        id: imsg.id
                    };
                        dequeues[i] = True;
                        any_activity = True;
                    end else begin
                        staging[out_port] = tagged Valid imsg;
                        dequeues[i] = True;
                        any_activity = True;
                    end
                end
            end
        end

        input_used      <= dequeues;
        compute_outputs <= staging;
        if (any_activity) activityWire <= True;
    endrule

    // ---------- Passthrough rule (unchanged style) ----------
    rule passthrough (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (i < fromInteger(valueOf(NUM_OUTPUTS)) &&& compute_outputs[i] matches tagged Valid .msg) cond1_val = True;
            if (i < fromInteger(valueOf(NUM_INPUTS))  &&& input_used[i]) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;

            if (combined_cond) begin
                if (cond1_val &&& i < fromInteger(valueOf(NUM_OUTPUTS)) &&& compute_outputs[i] matches tagged Valid .msg &&& outs[i].notFull)
                    outs[i].enq(msg);
                if (cond2_val &&& i < fromInteger(valueOf(NUM_INPUTS)) &&& ins[i].notEmpty)
                    ins[i].deq;
            end
            else if (i < fromInteger(valueOf(NUM_INPUTS)) &&& i < fromInteger(valueOf(NUM_OUTPUTS))
                     &&& i != extend(pulse_in_idx) &&& i != extend(output_idx)
                     &&& ins[i].notEmpty &&& outs[i].notFull) begin
                if (ins[i].first.body matches tagged Tag_Inner .inner_tuple
                    &&& isValid(my_id)
                    &&& ins[i].first.id.sid == my_id.Valid.sid
                    &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    let next_tuple = tuple4(tpl_1(inner_tuple),
                                            tpl_2(inner_tuple),
                                            tpl_3(inner_tuple) + 1,
                                            tpl_4(inner_tuple));
                    let outmsg = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: ins[i].first.id
                    };
                    outs[i].enq(outmsg);
                    ins[i].deq;
                end else begin
                    outs[i].enq(ins[i].first);
                    ins[i].deq;
                end
            end
        end
    endrule

    // ---------- Methods ----------
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        doneReading <= False;
        metaReady   <= False;

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AR_Dynamic .x) begin
            output_idx   <= x.output_idx;
            pulse_in_idx <= x.pulse_in_idx;
            tensor_shape <= x.tensor_shape;
            out_shape    <= x.out_shape;
            stride       <= x.stride;
            transposed   <= x.transposed;
            file_path_id <= x.file_path_id;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin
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
        if (state matches tagged Tag_AR_Dynamic .s) begin
            idxV      <= s.idxV;
            extent    <= s.extent;
            activeReg <= s.activeReg;
            lastDim   <= s.lastDim;
            totalTiles <= s.totalTiles;
            emitted   <= s.emitted;
            metaReady <= True;
            doneReading <= False;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        metaReady <= False;
        doneReading <= False;
        idxV <= replicate(0);
        extent <= replicate(1);
        activeReg <= replicate(False);
        lastDim <= 0;
        totalTiles <= 0;
        emitted <= 0;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule



// ================== Random Reader (address-driven) ==================
module mkAR_Random#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs, 
    Reg#(SelectedIOUnit) selected_io_unit,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
  )(ReconfigurableIOUnitChild_IFC#(AR_DynCfg, AR_DynState));

    let allocated = selected_io_unit == AR_Random_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    // config parameters
    Reg#(PortID) output_idx <- mkReg(0);
    Reg#(PortID) addr_in_idx <- mkReg(0);
    Reg#(Bool) transposed <- mkReg(False);
    Reg#(Int#(32)) base_addr <- mkReg(0);
    Reg#(Int#(32)) file_path_id <- mkReg(0);
    Reg#(Int#(32)) scale_row <- mkReg(0);
    Reg#(Int#(32)) scale_col <- mkReg(0);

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
    rule init (!opened && allocated && !reconfiguring);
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

    Wire#(Vector#(NUM_INPUTS, Bool)) input_used <- mkDWire(replicate(False));
    Wire#(Vector#(NUM_OUTPUTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));

    rule compute (allocated && opened && metaReady && !reconfiguring);
        Vector#(NUM_INPUTS, Bool) dequeues = replicate(False);
        Bool any_activity = False;
        Vector#(NUM_OUTPUTS, Maybe#(ChannelMessage)) outputs = replicate(tagged Invalid);

        // Latch next logical address if we don't have a request
        if (!haveReq &&& ins[addr_in_idx].notEmpty) begin
            let addr_msg = ins[addr_in_idx].first;
            if (addr_msg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& addr_msg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                if (inner_data matches tagged Tag_Scalar .s) begin
                    logicalAddr <= s;
                    blockBase   <= toU32(base_addr);
                    r <= 0; c <= 0;
                    haveReq <= True;
                    dequeues[addr_in_idx] = True;
                    any_activity = True;
                end
            end
        end

        // Emit next tile for current request
        if (haveReq &&& outs[output_idx].notFull) begin
            let line = physLine(blockBase, logicalAddr, sr_u, sc_u, r, c, transposed);
            let mt = tagged Valid mkHelloIOTile();
            if (mt matches tagged Valid .tile) begin
                let st = stopFor(r, c, sr_u, sc_u);
                Bool isLast = (c + 1 == sc_u) && (r + 1 == sr_u);
                EndToken end_token = isLast ? 1 : 0;
                GlobalPortID gen_id = isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_IO}, pid: 0};
                outputs[output_idx] = tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile, st, unpack(zeroExtend(stage_position)) + 1, end_token),
                    id: gen_id
                };
                any_activity = True;

                // advance (row-major over the block)
                if (c + 1 < sc_u) begin
                    c <= c + 1;
                end else begin
                    c <= 0;
                    if (r + 1 < sr_u) begin
                        r <= r + 1;
                    end else begin
                        haveReq <= False;
                    end
                end
            end
        end

        // Pass through other input ports (not addr_in_idx) to corresponding output ports
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_INPUTS)); i = i + 1) begin
            if (i != extend(addr_in_idx) &&& ins[i].notEmpty &&& outs[i].notFull) begin
                let imsg = ins[i].first;
                // Map input port to output port (assuming same index for pass-through)
                UInt#(32) out_port = i;
                if (out_port < fromInteger(valueOf(NUM_OUTPUTS)) &&& out_port != extend(output_idx)) begin
                    if (imsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& imsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                        // Increment stage and pass through
                        let {inner_data, st, inner_count, end_token} = inner_tuple;
                        outputs[out_port] = tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(inner_data, st, unpack(zeroExtend(stage_position)) + 1, end_token),
                            id: imsg.id
                        };
                        dequeues[i] = True;
                        any_activity = True;
                    end else begin
                        // Pass through all other data
                        outputs[out_port] = tagged Valid imsg;
                        dequeues[i] = True;
                        any_activity = True;
                    end
                end
            end
        end

        input_used <= dequeues;
        compute_outputs <= outputs;
        if (any_activity) begin
            activityWire <= True;
        end
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (i < fromInteger(valueOf(NUM_OUTPUTS)) &&& compute_outputs[i] matches tagged Valid .msg) cond1_val = True;
            if (i < fromInteger(valueOf(NUM_INPUTS)) &&& input_used[i]) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (cond1_val &&& i < fromInteger(valueOf(NUM_OUTPUTS)) &&& compute_outputs[i] matches tagged Valid .msg &&& outs[i].notFull) begin
                    outs[i].enq(msg);
                end
                if (cond2_val &&& i < fromInteger(valueOf(NUM_INPUTS)) &&& ins[i].notEmpty) begin
                    ins[i].deq;
                end
            end else 
            if (i < fromInteger(valueOf(NUM_INPUTS)) &&& i < fromInteger(valueOf(NUM_OUTPUTS)) &&& i != extend(addr_in_idx) &&& i != extend(output_idx) &&& ins[i].notEmpty &&& outs[i].notFull) begin 
                if (ins[i].first.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& ins[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    let next_tuple = tuple4(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1, tpl_4(inner_tuple));
                    let outmsg = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: ins[i].first.id
                    };
                    outs[i].enq(outmsg);
                    ins[i].deq;
                end else begin 
                    outs[i].enq(ins[i].first); // passthrough input to output
                    ins[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (allocated && opened) begin
            // r.close();
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AR_Random .x) begin
            output_idx   <= x.output_idx;
            addr_in_idx  <= x.addr_in_idx;
            transposed   <= x.transposed;
            base_addr    <= x.base_addr;
            file_path_id <= x.file_path_id;
            scale_row    <= x.scale_row;
            scale_col    <= x.scale_col;
            r <= 0;
            c <= 0;
            haveReq <= False;
        end else begin
            // Reset state when config doesn't match (deallocated)
            r <= 0;
            c <= 0;
            haveReq <= False;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin
            state = tagged Valid tagged Tag_AR_Random AR_RandState { r: r, c: c };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_AR_Random .s) begin
            r <= s.r;
            c <= s.c;
            haveReq <= True;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        metaReady <= False;
        r <= 0;
        c <= 0;
        haveReq <= False;
        sr_u <= 0;
        sc_u <= 0;
        blkTiles <= 0;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== Linear Writer ==================
module mkAW_Linear#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Reg#(SelectedIOUnit) selected_io_unit,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
)(ReconfigurableIOUnitChild_IFC#(AW_LinearCfg, AW_LinearState));

    let allocated = selected_io_unit == AW_Linear_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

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
    rule init (!opened && allocated && !reconfiguring);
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

    Wire#(Vector#(NUM_INPUTS, Bool)) input_used <- mkDWire(replicate(False));

    // ---- consume exactly totalNeeded tiles; write one line per tile ----
    rule compute (allocated && opened && metaReady && !doneWriting && !reconfiguring);
        Vector#(NUM_INPUTS, Bool) dequeues = replicate(False);

        // Handle input for selected slot
        if (ins[input_idx].notEmpty) begin
            let inmsg = ins[input_idx].first;
            if (inmsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inmsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                if (inner_data matches tagged Tag_Tile .tile) begin
                    $fdisplay(fh, "%064h", tile);        // write 256b as hex, 1 line
                    dequeues[input_idx] = True;
                    seen <= seen + 1;
                    activityWire <= True;

                    if (seen + 1 == totalNeeded) begin
                        $fclose(fh);
                        doneWriting <= True;
                        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AW_Linear: wrote %0d tiles", totalNeeded));
                    end
                end
            end else begin
                // drop non-matching messages safely
                dequeues[input_idx] = True;
                activityWire <= True;
            end
        end

        input_used <= dequeues;
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_INPUTS)); i = i + 1) begin
            if (input_used[i] &&& ins[i].notEmpty) begin
                ins[i].deq;
            end
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (allocated && opened) begin
            // best-effort close on reconfig
            $fclose(fh);
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AW_Linear .x) begin
            input_idx     <= x.input_idx;
            tensor_shape  <= x.tensor_shape;
            file_path_id  <= x.file_path_id;
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
        end else begin
            // Reset state when config doesn't match (deallocated)
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_AW_Linear AW_LinearState {seen: seen};
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_AW_Linear .s) begin
            seen <= s.seen;
            append_mode <= True;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        metaReady <= False;
        seen <= 0;
        append_mode <= False;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== Random Writer (pulse-gated, stride-aware) ==================
module mkAW_Random#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins,
    Reg#(SelectedIOUnit) selected_io_unit,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
)(ReconfigurableIOUnitChild_IFC#(AW_RandCfg, AW_RandState));

    let allocated = selected_io_unit == AW_Random_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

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
    rule init (!opened && allocated && !reconfiguring);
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
    rule run (allocated && opened && metaReady && !doneWriting && !reconfiguring);
        Bool activity = False;

        Vector#(NUM_INPUTS, Bool) output_full = newVector;
        Vector#(NUM_INPUTS, Maybe#(ChannelMessage)) inner_inputs = replicate(tagged Invalid);
        for (Integer i = 0; i < valueOf(NUM_INPUTS); i = i + 1) begin
            if (ins[i].notEmpty) begin
                inner_inputs[i] = tagged Valid ins[i].first;
            end
        end
        Vector#(NUM_INPUTS, Bool) dequeues = replicate(False);

        // Latch next logical address if we don't have one
        if (!haveAddr &&& inner_inputs[input_addr_idx] matches tagged Valid .addr_msg) begin
            if (addr_msg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& addr_msg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                if (inner_data matches tagged Tag_Scalar .addr) begin
                    curAddr  <= unpack(zeroExtend(pack(addr)));
                    haveAddr <= True;
                    blkCount <= 0;
                    dequeues[input_addr_idx] = True;
                    activity = True;
                end
            end
        end

        // Consume tiles for current block
        if (haveAddr &&& inner_inputs[input_data_idx] matches tagged Valid .data_msg) begin
            if (data_msg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& data_msg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                if (inner_data matches tagged Tag_Tile .tile) begin
                    let row  = blkCount / sc_u;
                    let col  = blkCount % sc_u;

                    let base_u   = toU32(base_addr);
                    UInt#(32) addr_u   = curAddr;
                    let line     = base_u + (addr_u * blkTiles) + (row * sc_u) + col;
                    `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AW_Random: addr=%0d row=%0d col=%0d -> line=%0d", addr_u, row, col, line));
                    $fwrite(fh, "%h\n", tile);

                    dequeues[input_data_idx] = True;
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
                dequeues[input_data_idx] = True;
                activity = True;
            end
        end

        // Pass through other ports (but AW_Random has no outputs, so this is just for consistency)

        // Commit the changes
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_INPUTS)); i = i + 1) begin
            if (dequeues[i] &&& ins[i].notEmpty) begin
                ins[i].deq;
            end
        end
        activityWire <= activity;
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (allocated && opened) begin
            $fclose(fh);
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AW_Random .x) begin
            input_data_idx <= x.input_data_idx;
            input_addr_idx <= x.input_addr_idx;
            tensor_shape  <= x.tensor_shape;
            base_addr      <= x.base_addr;
            file_path_id  <= x.file_path_id;
            scale_row     <= x.scale_row;
            scale_col     <= x.scale_col;
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            haveAddr <= False;
        end else begin
            // Reset state when config doesn't match (deallocated)
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            haveAddr <= False;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_AW_Random AW_RandState {seen: seen, curAddr: curAddr};
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_AW_Random .s) begin
            seen <= s.seen;
            curAddr <= s.curAddr;
            haveAddr <= True;
            append_mode <= True;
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
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== SelectGen child (stub) ==================

// TODO: Tensor shape affects stop tokens in theory! If we have more than just a Batch dim. 
module mkSelectGen#(
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,
    Reg#(SelectedIOUnit) selected_io_unit,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
  )(ReconfigurableIOUnitChild_IFC#(SelectGenCfg, SelectGenState));

    Reg#(Bool) configured <- mkReg(False);
    let allocated = selected_io_unit == SelectGen_Selected;

    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    Reg#(PortID)     output_idx  <- mkReg(0);
    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Int#(32))  file_path_id <- mkReg(0);

    Reg#(Int#(32)) nextIdx <- mkReg(0);
    Reg#(Bool) opened <- mkReg(False);

    // file-backed selector reader
    SelectGenReader r <- mkSelectGenReader();

    rule kick_open (allocated && nextIdx < 64 && !opened && !reconfiguring);
        r.open(pathForId(file_path_id));
        // Don't reset nextIdx here - it should be set by set_new_config or set_state
        opened <= True;
        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("SELECTGEN: opened selector file id=%0d, resuming at nextIdx=%0d", file_path_id, nextIdx));
    endrule

    // read once, emit once
    rule stream (allocated && opened && r.ready() && nextIdx < 64 && outs[output_idx].notFull && !reconfiguring);
        let sel128 <- r.read(nextIdx);
        Bit#(256) tile = zeroExtend(pack(sel128));
        StopToken st = (nextIdx == 63) ? 4 : 3;
        EndToken end_token = (nextIdx == 63) ? 1 : 0;
        GlobalPortID gen_id = isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_IO}, pid: 0};
        outs[output_idx].enq(ChannelMessage { 
            body: tagged Tag_Inner tuple4(tagged Tag_Tile tile, st, unpack(zeroExtend(stage_position)) + 1, end_token),
            id: gen_id
        });
        nextIdx <= nextIdx + 1;
        activityWire <= True;
    endrule

    rule close_when_done (opened && nextIdx == 64 && !reconfiguring);
        r.close();
        opened <= False;
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (allocated && opened) begin
            r.close();
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_SelectGen .x) begin
            output_idx <= x.output_idx;
            tensor_shape <= x.tensor_shape;
            file_path_id <= x.file_path_id;
            // Initialize nextIdx to 0 for new configuration (will be overwritten by set_state if restoring)
            nextIdx <= 0;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin
            state = tagged Valid tagged Tag_SelectGen SelectGenState{ nextIdx: nextIdx };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_SelectGen .s) begin
            nextIdx <= s.nextIdx;
        end
    endmethod
    
    method Action set_default_config();
        reconfiguring.send();
        nextIdx <= 0;
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== MetaDataGen child (stub) ==================

// TODO: Tensor shape affects stop tokens in theory! If we have more than just a Batch dim. 
module mkMetaDataGen#(
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs,
    Reg#(SelectedIOUnit) selected_io_unit,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
  )(ReconfigurableIOUnitChild_IFC#(MetaDataGenCfg, MetaDataGenState));

    let allocated = selected_io_unit == MetaDataGen_Selected;
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    Reg#(PortID)     output_idx  <- mkReg(0);
    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Int#(32))  file_path_id <- mkReg(0);

    Reg#(Int#(32)) nextIdx <- mkReg(0);
    Reg#(Bool) opened <- mkReg(False);

    // file-backed metadata reader
    MetaDataGenReader r <- mkMetaDataGenReader();

    rule kick_open (allocated && !opened && !reconfiguring);
        r.open(pathForId(file_path_id));
        // Don't reset nextIdx here - it should be set by set_new_config or set_state
        opened <= True;
        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("METADATAGEN: opened metadata file id=%0d, resuming at nextIdx=%0d", file_path_id, nextIdx));
    endrule

    // read once, emit once
    rule stream (allocated && opened && r.ready() && nextIdx < 64 && outs[output_idx].notFull && !reconfiguring);
        let sel128 <- r.read(nextIdx);
        Bit#(256) tile = zeroExtend(pack(sel128));
        StopToken st = (nextIdx == 63) ? 4 : 3;
        EndToken end_token = (nextIdx == 63) ? 1 : 0;
        GlobalPortID gen_id = isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_IO}, pid: 0};
        outs[output_idx].enq(ChannelMessage { 
            body: tagged Tag_Inner tuple4(tagged Tag_Tile tile, st, unpack(zeroExtend(stage_position)) + 1, end_token),
            id: gen_id
        });
        nextIdx <= nextIdx + 1;
        activityWire <= True;
    endrule

    rule close_when_done (opened && nextIdx == 64 && !reconfiguring);
        r.close();
        opened <= False;
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (allocated && opened) begin
            r.close();
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_MetaDataGen .x) begin
            output_idx <= x.output_idx;
            tensor_shape <= x.tensor_shape;
            file_path_id <= x.file_path_id;
            nextIdx <= 0;
        end else begin
            // Reset state when config doesn't match (deallocated)
            nextIdx <= 0;
        end

        Maybe#(ReconfigurableIOUnitState) state = tagged Invalid;
        if (allocated) begin
            state = tagged Valid tagged Tag_MetaDataGen MetaDataGenState{ nextIdx: nextIdx };
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableIOUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_MetaDataGen .s) begin
            nextIdx <= s.nextIdx;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        nextIdx <= 0;
    endmethod

    method Bool active();
        return activityWire;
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
    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
    method Action set_state(Maybe#(ReconfigurableIOUnitState) st);
    method Action set_default_config();
    method Bool active();
endinterface

module mkReconfigurableIOUnit#(
Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) inputs,
Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outputs,
Reg#(Maybe#(GlobalPortID)) my_id,
Bit#(4) id
) (ReconfigurableIOUnit_IFC);

    Reg#(SelectedIOUnit) selected_io_unit <- mkReg(None_Selected);
    Reg#(SelectedIOUnit) allocated_io_unit <- mkReg(None_Selected);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Maybe#(ReconfigurableIOUnitConfig)) last_cfg <- mkReg(tagged Invalid);

    let ar_linear <- mkAR_Linear(outputs, allocated_io_unit, my_id, id);
    let ar_dynamic <- mkAR_Dynamic(inputs, outputs, allocated_io_unit, my_id, id);
    let ar_random <- mkAR_Random(inputs, outputs, allocated_io_unit, my_id, id);
    let aw_linear <- mkAW_Linear(inputs, allocated_io_unit, my_id, id);
    let aw_random <- mkAW_Random(inputs, allocated_io_unit, my_id, id);
    let select_gen <- mkSelectGen(outputs, allocated_io_unit, my_id, id);
    let meta_data_gen <- mkMetaDataGen(outputs, allocated_io_unit, my_id, id);

    rule pass_none if (allocated_io_unit == None_Selected && !reconfiguring);
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (inputs[i].notEmpty &&& outputs[i].notFull) begin 
                if (inputs[i].first.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inputs[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                    let next_tuple = tuple4(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1, tpl_4(inner_tuple));
                    let outmsg = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: inputs[i].first.id
                    };
                    outputs[i].enq(outmsg);
                    inputs[i].deq;
                end else begin 
                    outputs[i].enq(inputs[i].first);
                    inputs[i].deq;
                end
            end 
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableIOUnitState)) set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg);
        reconfiguring.send();
        last_cfg <= cfg;
        selected_io_unit <= get_selected_io(cfg);
        if (cfg matches tagged Valid .v) begin 
            let _unused = `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("Put IO Unit into configuration ", fshow(v)));
        end 

        Vector#(7, Maybe#(ReconfigurableIOUnitState)) c_old;
        c_old[0] <- ar_linear.set_new_config(cfg);
        c_old[1] <- ar_dynamic.set_new_config(cfg);
        c_old[2] <- ar_random.set_new_config(cfg);
        c_old[3] <- aw_linear.set_new_config(cfg);
        c_old[4] <- aw_random.set_new_config(cfg);
        c_old[5] <- select_gen.set_new_config(cfg);
        c_old[6] <- meta_data_gen.set_new_config(cfg);

        Maybe#(ReconfigurableIOUnitState) c_to_store = tagged Invalid;
        for (UInt#(32) i = 0; i < 7; i = i + 1) begin 
            if (c_old[i] matches tagged Valid .c) begin 
                c_to_store = c_old[i];
            end 
        end

        allocated_io_unit <= None_Selected;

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

            allocated_io_unit <= selected_io_unit;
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

        allocated_io_unit <= selected_io_unit;
    endmethod

    method Bool active();
        return ar_linear.active() || ar_dynamic.active() || ar_random.active() || aw_linear.active() || aw_random.active() || select_gen.active() || meta_data_gen.active();
    endmethod

endmodule
