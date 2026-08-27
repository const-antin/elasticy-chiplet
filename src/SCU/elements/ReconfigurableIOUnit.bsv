import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import ConfigReg::*;
import IOHelper::*;
import SelectGenHelper::*;
import MetaDataGenHelper::*;
import Configs::*;
import Transpose_tile::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import StmtFSM::*;
import PathForId::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLEIOUNIT 0
`include "DebugCommon.bsv"
`define DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(args) (`DEBUG_RECONFIGURABLEIOUNIT != 0 ? $display args : noAction)

`ifdef DEBUG_AW_TRACE
`define AW_TRACE_DISPLAY(args) $display args
`else
`define AW_TRACE_DISPLAY(args) if (False) $display args
`endif

// TODO SOMEDAY: If we can read select gen and meta data gen, we should presumably be able to write them as well. 

typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS; 

typedef 8 MAX_RANK;

function String pathForId(Int#(32) id);
  return PathForId::pathForId(unpack(truncate(pack(id))));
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
    KVRead_Selected,
    KVWrite_Selected,
    AR_Const_Selected,
    None_Selected
} SelectedIOUnit deriving (Bits, Eq, FShow);

// ================== Generic child interface ==================
interface AR_Linear;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Bool all_outputs_end_token_dequeued();
endinterface

function Vector#(64, UInt#(32)) mkDefaultRaggedExtents();
    Vector#(64, UInt#(32)) v = replicate(0);
    for (Integer i = 0; i < 64; i = i + 1)
        v[i] = fromInteger(i + 1);
    return v;
endfunction

// ================== Reader mode children (stubs) ==================
(* synthesize *)
module mkAR_Linear#(
    Bit#(4) stage_position
    ) (AR_Linear);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_pending_end_token <- mkReg(False);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    // config parameters
    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) out_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) stride <- mkReg(replicate(0));
    Reg#(Vector#(8, Bool)) ragged <- mkReg(replicate(False));
    Reg#(Bool) transposed <- mkReg(False);
    Reg#(Int#(32)) file_path_id <- mkReg(0);
    Reg#(Int#(32)) ragged_file_path_id <- mkReg(-1);
    Reg#(Vector#(64, UInt#(32))) raggedExtents <- mkReg(mkDefaultRaggedExtents());
    Reg#(Bool) raggedReady <- mkReg(True);
    Reg#(Bool) raggedLoading <- mkReg(False);
    Reg#(UInt#(7)) raggedLi <- mkReg(0);
    `ifndef SYNTHESIS
    Reg#(File) raggedFh <- mkRegU;
    `endif
    Reg#(GlobalPortID) id <- mkRegU;

`ifdef AR_LINEAR_HEARTBEAT
    Reg#(Bit#(32)) rg_ar_hb <- mkReg(0);   // [T1] reader-stall diagnostic
`endif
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

    `ifndef SYNTHESIS
    function ActionValue#(Tuple2#(Bool, UInt#(32))) scanHex32_local(File fh);
        actionvalue
            Bit#(32) acc = 0;
            Int#(32) c0 <- $fgetc(fh);
            Tuple2#(Bool, UInt#(32)) rv = tuple2(False, 0);
            if (c0 != -1) begin
                Bit#(8) c = truncate(pack(c0));
                Bit#(4) h =
                    (c >= 8'h30 && c <= 8'h39) ? truncate(c - 8'h30) :
                    (c >= 8'h41 && c <= 8'h46) ? truncate(c - 8'h41 + 8'd10) :
                    (c >= 8'h61 && c <= 8'h66) ? truncate(c - 8'h61 + 8'd10) : 4'h0;
                acc = (acc << 4) | zeroExtend(h);
                for (Integer k = 1; k < 8; k = k + 1) begin
                    Int#(32) ci <- $fgetc(fh);
                    if (ci != -1) begin
                        Bit#(8) cc = truncate(pack(ci));
                        Bit#(4) hh =
                            (cc >= 8'h30 && cc <= 8'h39) ? truncate(cc - 8'h30) :
                            (cc >= 8'h41 && cc <= 8'h46) ? truncate(cc - 8'h41 + 8'd10) :
                            (cc >= 8'h61 && cc <= 8'h66) ? truncate(cc - 8'h61 + 8'd10) : 4'h0;
                        acc = (acc << 4) | zeroExtend(hh);
                    end
                end
                Int#(32) cr <- $fgetc(fh);
                if (cr == 13) begin Int#(32) _lf <- $fgetc(fh); end
                rv = tuple2(True, unpack(acc));
            end
            return rv;
        endactionvalue
    endfunction
    `endif

    function StopToken stopOf(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV, Vector#(8, Bool) raggedV, Vector#(64, UInt#(32)) ragExtV);
        StopToken st = 0;
        Bool carry = True;
        UInt#(4) activeDimsSeen = 0;
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d]) begin
                activeDimsSeen = activeDimsSeen + 1;
                UInt#(32) effExt = extV[d];
                if (d > 0) begin
                    if (raggedV[d-1]) effExt = min(effExt, ragExtV[iV[d-1]]);
                end
                Bool end_d = (iV[d] + 1 == effExt);
                if (carry && end_d) st = unpack(zeroExtend(pack(activeDimsSeen)));
                carry = carry && end_d;
            end
        end
        return st;
    endfunction

    function Vector#(8, UInt#(32)) bump(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV, Vector#(8, Bool) raggedV, Vector#(64, UInt#(32)) ragExtV);
        Vector#(8, UInt#(32)) o = iV;
        Bool carry = True;
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d] && carry) begin
                UInt#(32) effExt = extV[d];
                if (d > 0) begin
                    if (raggedV[d-1]) effExt = min(effExt, ragExtV[o[d-1]]);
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

    // Stop token over logical (non-inner) dims: the two innermost active dims
    // form the physical tile; outer dims share one logical-tile stop
    // (dfsim address_readers.rs logical_tile_stop — ragged is ignored there).
    function TileSt logicalTileStop(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV);
        Vector#(8, Bool) isInner = replicate(False);
        UInt#(4) innerCount = 0;
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d] && innerCount < 2) begin
                isInner[d] = True;
                innerCount = innerCount + 1;
            end
        end
        Vector#(8, UInt#(32)) ltExt = replicate(1);
        Vector#(8, Bool)      ltAct = replicate(False);
        Vector#(8, UInt#(32)) ltIdx = replicate(0);
        for (Integer d = 0; d < 8; d = d + 1) begin
            if (!isInner[d]) begin
                ltExt[d] = extV[d];
                ltAct[d] = actV[d];
                ltIdx[d] = iV[d];
            end
        end
        StopToken lt = stopOf(ltIdx, ltExt, ltAct, replicate(False), mkDefaultRaggedExtents());
        return unpack(pack(lt));
    endfunction

    // ---- open once (you already had something like this) ----4
    rule init (!opened && configured == CONFIGURED && !reconfiguring);
        doneReading <= False;
        opened <= True;
        tile_counter <= 0;
    endrule

    rule start_ragged_load (opened && !raggedReady && !raggedLoading && configured == CONFIGURED && !reconfiguring);
        `ifndef SYNTHESIS
        if (ragged_file_path_id >= 0) begin
            let path = pathForId(ragged_file_path_id);
            File fh <- $fopen(path, "r");
            if (fh == InvalidFile) begin
                raggedExtents <= mkDefaultRaggedExtents();
                raggedReady <= True;
            end else begin
                raggedFh <= fh;
                raggedLi <= 0;
                raggedExtents <= mkDefaultRaggedExtents();
                raggedLoading <= True;
            end
        end else begin
            raggedExtents <= mkDefaultRaggedExtents();
            raggedReady <= True;
        end
        `else
        raggedExtents <= mkDefaultRaggedExtents();
        raggedReady <= True;
        `endif
    endrule

    `ifndef SYNTHESIS
    rule do_ragged_load (raggedLoading);
        let r <- scanHex32_local(raggedFh);
        if (!tpl_1(r)) begin
            $fclose(raggedFh);
            raggedLoading <= False;
            raggedReady <= True;
        end else begin
            Vector#(64, UInt#(32)) t = raggedExtents;
            t[raggedLi] = tpl_2(r);
            raggedExtents <= t;
            if (raggedLi == 63) begin
                $fclose(raggedFh);
                raggedLoading <= False;
                raggedReady <= True;
            end else begin
                raggedLi <= raggedLi + 1;
            end
        end
    endrule
    `endif

    rule derive_meta (opened && !metaReady && raggedReady && configured == CONFIGURED && !reconfiguring);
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
            let st = stopOf(idxV, extent, activeReg, ragged, raggedExtents);
            let lt_stop = logicalTileStop(idxV, extent, activeReg);

            let t = transposed ? transpose_tile(tile) : tile;

            // Generate Tag_Data message with appropriate stage
            
            // finish if we just ended highest active dim
            // Also check if we're at the final position (all dims at max-1)
            Bool atFinalPos = True;
            for (Integer d = 0; d < 8; d = d + 1) begin
                if (activeReg[d]) begin
                    UInt#(32) effExt = extent[d];
                    if (d > 0) begin
                        if (ragged[d-1]) effExt = min(effExt, raggedExtents[idxV[d-1]]);
                    end
                    atFinalPos = atFinalPos && (idxV[d] + 1 == effExt);
                end
            end

            Bool willBeDone = ((st == unpack(zeroExtend(pack(lastDim))) && lastDim != 0) || atFinalPos);

            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, lt_stop),
                id: id
            };

            if (willBeDone) begin
                rg_pending_end_token <= True;
                doneStaged <= tagged Valid True;
            end
            else begin
                let nextIdxV = bump(idxV, extent, activeReg, ragged, raggedExtents);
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
                    rg_pending_end_token <= True;
                    doneStaged <= tagged Valid True;
                end
            end
        end
    endrule

    rule emit_end_token (configured == CONFIGURED && rg_pending_end_token && !reconfiguring);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: id
        };
    endrule

    // [T1] Why does this reader stop? The walker advances only in ack()
    // (`idxV <= nextIdxStaged`), so "not producing" and "not being acked" are
    // the SAME state -- which is why the earlier "all FIFOs empty, simply not
    // producing" reading was ambiguous. This prints every gate of `rule run`
    // plus how far the index actually got and how many tiles were acked
    // (`tile_counter`), so a parked reader is distinguishable from a
    // backpressured one. Reads ONLY registers -- reading `output_message`
    // (a DWire written by run/emit_end_token) closes a scheduling cycle
    // set_new_config -> emit_end_token -> heartbeat -> set_new_config (G0041),
    // so it must not be touched here.
`ifdef AR_LINEAR_HEARTBEAT
    rule ar_linear_heartbeat;
        rg_ar_hb <= rg_ar_hb + 1;
        if (rg_ar_hb[11:0] == 0 && configured == CONFIGURED) begin
            `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("[%0t] AR_HB sid=%0d pid=%0d opened=%0d meta=%0d rgReady=%0d rgLoad=%0d done=%0d pend_et=%0d tiles=%0d idx=[%0d %0d %0d %0d] ext=[%0d %0d %0d %0d] lastDim=%0d",
                $time, id.sid.id, id.pid,
                pack(opened), pack(metaReady), pack(raggedReady), pack(raggedLoading),
                pack(doneReading), pack(rg_pending_end_token), tile_counter,
                idxV[0], idxV[1], idxV[2], idxV[3],
                extent[0], extent[1], extent[2], extent[3],
                lastDim));
        end
    endrule
`endif

    interface SendCommit send_data;
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod

        method Action ack();
            if (output_message matches tagged Valid .m &&& m.body matches tagged Tag_EndToken) begin
                rg_outputs_end_token_acked[1] <= True;
                rg_pending_end_token <= False;
                `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("[%0t] AR_Linear ET_ACK: end token acked!", $time));
            end
            if (nextIdxStaged matches tagged Valid .v) begin
                idxV <= v;
            end
            if (doneStaged matches tagged Valid .v) begin
                doneReading <= v;
            end
            if (output_message matches tagged Valid .m &&& m.body matches tagged Tag_Data .*) begin
                tile_counter <= tile_counter + 1;
            end
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        if (configured == CONFIGURED && opened) begin
            // r.close();
            opened <= False;
        end

        `ifndef SYNTHESIS
        if (raggedLoading) begin
            $fclose(raggedFh);
        end
        `endif

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AR_Linear .x) begin
            tensor_shape <= x.tensor_shape;
            out_shape <= x.out_shape;
            stride <= x.stride;
            transposed <= x.transposed;
            file_path_id <= x.file_path_id;
            ragged <= x.ragged;
            ragged_file_path_id <= x.ragged_file_path_id;
            raggedReady <= False;
            raggedLoading <= False;
            metaReady <= False;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
            idxV <= replicate(0);
            extent <= replicate(1);
            activeReg <= replicate(False);
            lastDim <= 0;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            rg_pending_end_token <= False;
        end else begin
            metaReady <= False;
            raggedReady <= False;
            raggedLoading <= False;
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
            rg_pending_end_token <= False;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule

// ================== AR_Const child ==================
// A source that emits `count` copies of one CONFIG-LITERAL tile (baked into
// `AR_ConstCfg.value` at compile time, e.g. a Scan's real per-invocation
// `ctr_max`), followed by one standalone Tag_EndToken, then never fires
// again -- no file, no off-chip read of any kind. `count` is one per loop invocation per Select
// control context (see `AR_ConstCfg`'s doc in Configs.bsv); emitting only
// once starved every context after the first, wedging any multi-invocation
// or multi-subtile-state Scan whose ctr came from a compiler Literal.
interface AR_Const;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;
    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkAR_Const#(
    Bit#(4) stage_position
    ) (AR_Const);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Reg#(Tile) literal_value <- mkReg(0);
    Reg#(UInt#(16)) sent_count <- mkReg(0);
    Reg#(UInt#(16)) total_count <- mkReg(1);
    Reg#(GlobalPortID) id <- mkRegU;

    rule emit (configured == CONFIGURED && sent_count < total_count);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile literal_value, 0, 0),
            id: id
        };
    endrule

    // One standalone end token after the whole burst (not one per copy): the
    // burst is a single stream of `count` tiles. Guarded on the owed-end-token
    // flag itself, mirroring mkCounter's own emit_end_token.
    rule emit_end_token (configured == CONFIGURED && sent_count >= total_count
                         && rg_outputs_end_token_acked[0] == False);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: id
        };
    endrule
    interface SendCommit send_data;
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod

        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end else begin
                sent_count <= sent_count + 1;
            end
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AR_Const .x) begin
            literal_value <= x.value;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
            sent_count <= 0;
            total_count <= (x.count == 0) ? 1 : x.count;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule

interface AR_Dynamic;
    interface RecvCommit#(ChannelMessageBits) recv_pulse;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Bool all_outputs_end_token_dequeued();
endinterface

// (* synthesize *)
module mkAR_Dynamic#(
    Bit#(4) stage_position
    )(AR_Dynamic);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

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
    Reg#(StopToken)                  rg_trigger_rank  <- mkReg(0);

    // ---------- Walker state ----------
    Reg#(Bool)                      opened        <- mkReg(False);
    Reg#(Bool)                      metaReady     <- mkReg(False);
    Reg#(Bool)                      doneReading   <- mkReg(False);
    Reg#(Bool)                      rg_pending_end_token <- mkReg(False);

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

    // Stop token over logical (non-inner) dims plus "at final logical tile"
    // flag (dfsim address_readers.rs logical_tile_stop).
    function Tuple2#(TileSt, Bool) logicalTileStop(Vector#(8, UInt#(32)) iV,
                                                   Vector#(8, UInt#(32)) extV,
                                                   Vector#(8, Bool)      actV);
        Vector#(8, Bool) isInner = replicate(False);
        UInt#(4) innerCount = 0;
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d] && innerCount < 2) begin
                isInner[d] = True;
                innerCount = innerCount + 1;
            end
        end
        Vector#(8, UInt#(32)) ltExt = replicate(1);
        Vector#(8, Bool)      ltAct = replicate(False);
        Vector#(8, UInt#(32)) ltIdx = replicate(0);
        for (Integer d = 0; d < 8; d = d + 1) begin
            if (!isInner[d]) begin
                ltExt[d] = extV[d];
                ltAct[d] = actV[d];
                ltIdx[d] = iV[d];
            end
        end
        StopToken lt = stopOf(ltIdx, ltExt, ltAct, replicate(False));
        Bool atFinal = True;
        for (Integer d = 0; d < 8; d = d + 1) begin
            if (ltAct[d]) atFinal = atFinal && (ltIdx[d] + 1 == ltExt[d]);
        end
        return tuple2(unpack(pack(lt)), atFinal);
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
                  &&& recv_msg.body matches tagged Tag_Data .inner_tuple
                  &&& tpl_2(inner_tuple) >= rg_trigger_rank);
        // Pulse-driven emit on pulse_in
        let base_addr = 0;
        let addr = addrOf(base_addr, stride, idxV);
        let mt = tagged Valid mkHelloIOTile(); // stubbed tile
        if (mt matches tagged Valid .tile) begin
            let st = stopOf(idxV, extent, activeReg, replicate(False));
            match {.lt_stop, .isLastLogical} = logicalTileStop(idxV, extent, activeReg);
            let t  = transposed ? transpose_tile(tile) : tile;
            let newEmitted = emitted + 1;
            Bool isLast = (newEmitted == totalTiles);
            StopToken new_st = isLast ? st + tpl_2(inner_tuple) - rg_trigger_rank : st;
            // dfsim: last logical tile lifts the trigger's t_st onto the burst
            // (lt_stop + input_t_st - max(trigger_rank - 2, 0)).
            TileSt trig_adj = (rg_trigger_rank > 2) ? unpack(pack(rg_trigger_rank - 2)) : 0;
            TileSt lt_out = isLastLogical ? lt_stop + tpl_3(inner_tuple) - trig_adj : lt_stop;

            data_out <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, new_st, lt_out),
                                                id: id
            };
        end
    endrule

    rule handle_end_token (configured == CONFIGURED && opened && !doneReading && !reconfiguring
                           &&& recv_msg.body matches tagged Tag_EndToken);
        rg_pending_end_token <= True;
        doneReading <= True;
        recv_pulse_accepted.send();
    endrule

    rule emit_end_token (configured == CONFIGURED && rg_pending_end_token && !reconfiguring);
        data_out <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: id
        };
    endrule

    // TEMP deadlock-debug: track the max pulse st this dynamic reader sees vs
    // its trigger_rank — confirms whether the trigger threshold is ever met.
    `ifndef SYNTHESIS
    Reg#(Bool) dbg_seen_any <- mkReg(False);
    Reg#(StopToken) dbg_max_pulse_st <- mkReg(0);
    `endif

    interface RecvCommit recv_pulse;
        method Action datain(ChannelMessageBits msg_bits);
            let m = unpack(msg_bits);
            recv_msg <= m;
            `ifndef SYNTHESIS
            if (m.body matches tagged Tag_Data .it &&& (!dbg_seen_any || tpl_2(it) > dbg_max_pulse_st)) begin
                dbg_seen_any <= True;
                dbg_max_pulse_st <= tpl_2(it);
                $display("ARDYN_PULSE sid=%0d new_max_pulse_st=%0d trigger_rank=%0d qualifies=%0d et=%0d",
                    id.sid.id, tpl_2(it), rg_trigger_rank, tpl_2(it) >= rg_trigger_rank, tpl_3(it));
            end
            `endif
        endmethod
        method Bool accept();
            Bool below_rank = False;
            if (recv_msg.body matches tagged Tag_Data .inner_tuple)
                below_rank = tpl_2(inner_tuple) < rg_trigger_rank;
            return configured == CONFIGURED
                && (recv_pulse_accepted || below_rank);
        endmethod
    endinterface 

    interface SendCommit send_data;
        method Action ack();
            if (maybe_channel_inner_stream_end(data_out)) begin
                rg_outputs_end_token_acked[1] <= True;
                rg_pending_end_token <= False;
            end
            if (data_out matches tagged Valid .m &&& m.body matches tagged Tag_Data .*) begin
                let newEmitted = emitted + 1;
                Bool isLast = (newEmitted == totalTiles);
                let st = stopOf(idxV, extent, activeReg, replicate(False));

                `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AR_Dyn: emitted=%0d / %0d, idxV=%v, ST=%0d",
                            newEmitted, totalTiles, idxV, st));

                if (isLast) begin
                    recv_pulse_accepted.send();
                    emitted <= 0;
                    idxV <= replicate(0);
                end
                else begin
                    emitted <= emitted + 1;
                    let nextIdxV = bump(idxV, extent, activeReg, replicate(False));
                    idxV <= nextIdxV;
                end
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, data_out);
        endmethod
    endinterface

    // ---------- Methods ----------
    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        doneReading <= False;
        metaReady   <= False;
        rg_pending_end_token <= False;

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AR_Dynamic .x) begin
            tensor_shape <= x.tensor_shape;
            out_shape    <= x.out_shape;
            stride       <= x.stride;
            transposed   <= x.transposed;
            file_path_id <= x.file_path_id;
            rg_trigger_rank <= x.trigger_rank;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
        end else begin 
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end 
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule

// ================== KV-cache Read (ragged burst) ==================
interface KvCacheReadUnit;
    interface RecvCommit#(ChannelMessageBits) recv_idx;
    interface RecvCommit#(ChannelMessageBits) recv_seq_len;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Bool all_outputs_end_token_dequeued();
endinterface

// Reuses mkAR_Dynamic's burst-walk machinery (addrOf/stopOf/bump/
// logicalTileStop), wrapped in an outer ragged-repeat loop: one (idx,
// seq_len) request fans out into seq_len bursts of the same out_shape walk,
// folding the request's own st/t_st/et into only the LAST tile of the LAST
// burst. Mirrors dfsim hwsim-df/operators/kv_cache.rs::KvCacheRead. Data
// stays placeholder/synthetic (mkHelloIOTile), matching AR_Dynamic/AR_Linear.
(* synthesize *)
module mkKvCacheRead#(
    Bit#(4) stage_position
    )(KvCacheReadUnit);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    Wire#(ChannelMessage) idx_msg <- mkWire;
    Wire#(ChannelMessage) seq_len_msg <- mkWire;
    PulseWire request_accepted <- mkPulseWire;
    Wire#(Maybe#(ChannelMessage)) data_out <- mkDWire(tagged Invalid);

    Reg#(GlobalPortID) id <- mkRegU;

    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) out_shape    <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) stride       <- mkReg(replicate(0));
    Reg#(Bool)                  transposed   <- mkReg(False);
    Reg#(Int#(32))               file_path_id <- mkReg(0);
    Reg#(StopToken)              rg_trigger_rank <- mkReg(0);
    Reg#(UInt#(64))              row_offset   <- mkReg(0);

    Reg#(Bool) opened <- mkReg(False);
    Reg#(Bool) metaReady <- mkReg(False);
    Reg#(Bool) doneReading <- mkReg(False);

    Reg#(Vector#(8, UInt#(32))) extent    <- mkReg(replicate(1));
    Reg#(Vector#(8, Bool))      activeReg <- mkReg(replicate(False));
    Reg#(Vector#(8, UInt#(32))) idxV      <- mkReg(replicate(0));
    Reg#(UInt#(4))              lastDim   <- mkReg(0);

    Reg#(UInt#(32)) totalTiles <- mkReg(0);
    Reg#(UInt#(32)) emitted    <- mkReg(0);

    Reg#(Bool)      have_request <- mkReg(False);
    Reg#(Bool)      rg_input_ended <- mkReg(False);
    Reg#(UInt#(32)) iterations_remaining <- mkReg(0);
    Reg#(UInt#(32)) base_row_addr <- mkReg(0);
    Reg#(StopToken) req_st  <- mkReg(0);
    Reg#(TileSt)    req_tst <- mkReg(0);

    function UInt#(32) addrOf(UInt#(32) base, Vector#(8, UInt#(32)) strideV, Vector#(8, UInt#(32)) iV);
        UInt#(32) a = base;
        for (Integer d = 0; d < 8; d = d + 1) a = a + iV[d] * strideV[d];
        return a;
    endfunction

    function StopToken stopOf(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV);
        StopToken st = 0;
        Bool carry = True;
        UInt#(4) activeDimsSeen = 0;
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
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d] && carry) begin
                if (o[d] + 1 < extV[d]) begin
                    o[d] = o[d] + 1;
                    carry = False;
                end else begin
                    o[d] = 0;
                end
            end
        end
        return o;
    endfunction

    function Tuple2#(TileSt, Bool) logicalTileStop(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV);
        Vector#(8, Bool) isInner = replicate(False);
        UInt#(4) innerCount = 0;
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d] && innerCount < 2) begin
                isInner[d] = True;
                innerCount = innerCount + 1;
            end
        end
        Vector#(8, UInt#(32)) ltExt = replicate(1);
        Vector#(8, Bool)      ltAct = replicate(False);
        Vector#(8, UInt#(32)) ltIdx = replicate(0);
        for (Integer d = 0; d < 8; d = d + 1) begin
            if (!isInner[d]) begin
                ltExt[d] = extV[d];
                ltAct[d] = actV[d];
                ltIdx[d] = iV[d];
            end
        end
        StopToken lt = stopOf(ltIdx, ltExt, ltAct);
        Bool atFinal = True;
        for (Integer d = 0; d < 8; d = d + 1) begin
            if (ltAct[d]) atFinal = atFinal && (ltIdx[d] + 1 == ltExt[d]);
        end
        return tuple2(unpack(pack(lt)), atFinal);
    endfunction

    rule init (!opened && configured == CONFIGURED && !reconfiguring);
        opened <= True;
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
                ld = ld + 1;
                tot = tot * ext[d];
            end
        end
        idxV <= replicate(0);
        extent <= ext;
        activeReg <= act;
        lastDim <= ld;
        totalTiles <= tot;
        emitted <= 0;
        metaReady <= True;
    endrule

    rule start_request (configured == CONFIGURED && opened && metaReady && !have_request &&& !reconfiguring
                         &&& idx_msg.body matches tagged Tag_Data .idx_tuple
                         &&& seq_len_msg.body matches tagged Tag_Data .seq_tuple);
        let {idx_data, idx_st, idx_tst} = idx_tuple;
        let {seq_data, seq_st, seq_tst} = seq_tuple;
        // Real producers (SelectGen, HwSimCounter) wrap a scalar index as a
        // resize()'d Tag_Tile, not Tag_Scalar -- nothing in this codebase ever
        // constructs Tag_Scalar. Match what's actually on the wire.
        if (idx_data matches tagged Tag_Tile .idx_t &&& seq_data matches tagged Tag_Tile .seq_t) begin
            UInt#(32) idx_v = unpack(truncate(idx_t));
            UInt#(32) seq_v = unpack(truncate(seq_t));
            // dfsim's KvCacheRead (hwsim-df/operators/kv_cache.rs) has no
            // trigger-rank filter on the (idx, seq_len) request itself --
            // every request unconditionally emits `seq_len` bursts, with
            // `trigger_rank` used purely as burst-arithmetic (matching
            // emit_dynamic_burst's `st.wrapping_sub(trigger_rank)`, which
            // wraps rather than guards). Unlike mkAR_Dynamic (which filters
            // the address/pulse stream that directly triggers a burst),
            // this unit's `idx` stream is not the stream mkAR_Dynamic's
            // trigger-rank filter was calibrated against, so no analogous
            // gate belongs here.
            have_request <= True;
            iterations_remaining <= (seq_v == 0) ? 0 : seq_v - 1;
            base_row_addr <= idx_v * truncate(row_offset);
            req_st <= idx_st;
            req_tst <= idx_tst;
            idxV <= replicate(0);
            emitted <= 0;
            request_accepted.send();
        end else begin
            // Silent-drop guard. This rule's guard only requires Tag_Data, so a
            // request whose idx/seq_len payload is some other Data variant lands
            // here: the rule fires, nothing happens, request_accepted is never
            // sent, and the unit simply never starts. From outside that is
            // indistinguishable from starvation -- no error, no stall counter,
            // nothing. It is exactly what made this node's entire test suite
            // time out having emitted zero tiles (the tests sent Tag_Scalar).
            `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("KvCacheRead: DROPPED request -- idx/seq_len payload is not Tag_Tile; producers must send a resize()'d Tag_Tile. idx=",
                fshow(idx_data), " seq=", fshow(seq_data)));
        end
    endrule

    rule compute (configured == CONFIGURED && opened && metaReady && have_request && !doneReading && !reconfiguring);
        let addr = addrOf(base_row_addr, stride, idxV);
        let mt = tagged Valid mkHelloIOTile();
        if (mt matches tagged Valid .tile) begin
            let st = stopOf(idxV, extent, activeReg);
            match {.lt_stop, .isLastLogical} = logicalTileStop(idxV, extent, activeReg);
            let t = transposed ? transpose_tile(tile) : tile;
            let newEmitted = emitted + 1;
            Bool isLastOfBurst = (newEmitted == totalTiles);
            Bool isFinalIteration = (iterations_remaining == 0);
            Bool isLastOverall = isLastOfBurst && isFinalIteration;
            // dfsim hwsim-df/operators/kv_cache.rs (KvCacheRead's `for i in
            // 0..seq_len_val` loop) picks the (input_st, input_t_st) that gets folded
            // into each ragged address' burst:
            //     let (input_st, input_t_st) =
            //         if is_last { (idx_t.st + 1, idx_t.t_st + 1) } else { (0, 0) };
            // i.e. ONLY the final ragged address carries the request's own stop ranks,
            // and each is bumped by one for the extra loop level the ragged repeat adds
            // (matching CacheReadAddrGen, whose last address bumps stop_level by one);
            // every earlier address folds in a plain 0.
            StopToken input_st  = isFinalIteration ? req_st  + 1 : 0;
            TileSt    input_tst = isFinalIteration ? req_tst + 1 : 0;
            // ...and address_readers.rs::emit_dynamic_burst then applies them per burst,
            // exactly like mkAR_Dynamic does per pulse: the burst's last tile for `st`,
            // every tile of the burst's last logical tile for `t_st`. (Gating these on
            // `isLastOverall` instead would leave non-final bursts un-normalised and
            // promote only a single tile of the final logical tile.)
            StopToken new_st = isLastOfBurst ? st + input_st - rg_trigger_rank : st;
            TileSt trig_adj = (rg_trigger_rank > 2) ? unpack(pack(rg_trigger_rank - 2)) : 0;
            TileSt lt_out = isLastLogical ? lt_stop + input_tst - trig_adj : lt_stop;

            data_out <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, new_st, lt_out),
                id: id
            };
        end
    endrule

    rule handle_control_end_tokens (configured == CONFIGURED && opened && metaReady && !have_request && !reconfiguring
                                    &&& idx_msg.body matches tagged Tag_EndToken
                                    &&& seq_len_msg.body matches tagged Tag_EndToken);
        rg_input_ended <= True;
        request_accepted.send();
    endrule

    rule forward_end_token (configured == CONFIGURED && opened && !have_request && rg_input_ended && !reconfiguring);
        data_out <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: id
        };
        doneReading <= True;
    endrule

    interface RecvCommit recv_idx;
        method Action datain(ChannelMessageBits msg_bits);
            idx_msg <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return request_accepted;
        endmethod
    endinterface

    interface RecvCommit recv_seq_len;
        method Action datain(ChannelMessageBits msg_bits);
            seq_len_msg <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return request_accepted;
        endmethod
    endinterface

    interface SendCommit send_data;
        method Action ack();
            if (maybe_channel_inner_stream_end(data_out)) begin
                rg_outputs_end_token_acked[1] <= True;
                rg_input_ended <= False;
            end
            if (data_out matches tagged Valid .m &&& m.body matches tagged Tag_Data .*) begin
                let newEmitted = emitted + 1;
                Bool isLastOfBurst = (newEmitted == totalTiles);
                if (isLastOfBurst) begin
                    if (iterations_remaining == 0) begin
                        have_request <= False;
                    end else begin
                        iterations_remaining <= iterations_remaining - 1;
                    end
                    idxV <= replicate(0);
                    emitted <= 0;
                end else begin
                    emitted <= newEmitted;
                    idxV <= bump(idxV, extent, activeReg);
                end
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, data_out);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        doneReading <= False;
        metaReady <= False;
        have_request <= False;
        rg_input_ended <= False;

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_KVRead .x) begin
            tensor_shape <= x.tensor_shape;
            out_shape <= x.out_shape;
            stride <= x.stride;
            transposed <= x.transposed;
            file_path_id <= x.file_path_id;
            rg_trigger_rank <= x.trigger_rank;
            row_offset <= x.row_offset;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule


// ================== Random Reader (address-driven) ==================
interface AR_Random;
    interface RecvCommit#(ChannelMessageBits) recv_addr;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_data;

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkAR_Random#(
  Bit#(4) stage_position
  )(AR_Random);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire dequeue_addr <- mkPulseWire;
    // Separate dequeue pulse for the End token, OR'd into accept() below.
    // Sharing dequeue_addr with `compute` would make the two rules conflict,
    // and since handle_end_token's predicate is a strict subset of compute's,
    // compute would win every time and the End would never be consumed.
    PulseWire addr_end_dequeue <- mkPulseWire;

    Wire#(ChannelMessage) addr_in <- mkWire;
    Wire#(Maybe#(ChannelMessage)) data_out <- mkDWire(tagged Invalid);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    PulseWire send_ack <- mkPulseWire;

    // config parameters
    Reg#(Bool) transposed <- mkReg(False);
    Reg#(Int#(32)) base_addr <- mkReg(0);
    Reg#(Int#(32)) file_path_id <- mkReg(0);
    Reg#(Int#(32)) scale_row <- mkReg(0);
    Reg#(Int#(32)) scale_col <- mkReg(0);

    Reg#(Bool) opened      <- mkReg(False);
    Reg#(Bool) metaReady   <- mkReg(False);
    Reg#(Bool) rg_pending_end_token <- mkReg(False);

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
        // Latch next logical address if we don't have a request
        if (!haveReq[0]
            &&& addr_in.body matches tagged Tag_Data .inner_tuple) begin
            let inner_data = tpl_1(inner_tuple); let st = tpl_2(inner_tuple); let t_st_in = tpl_3(inner_tuple);
            if (inner_data matches tagged Tag_Scalar .s) begin
                logicalAddr <= s;
                blockBase   <= toU32(base_addr);
                r[0] <= 0; c[0] <= 0;
                haveReq[0] <= True;
                dequeue_addr.send();
            end
        end

        // Emit next tile for current request
        if (haveReq[0]) begin
            let line = physLine(blockBase, logicalAddr, sr_u, sc_u, r[0], c[0], transposed);
            let mt = tagged Valid mkHelloIOTile();
            if (mt matches tagged Valid .tile) begin
                let st = stopFor(r[0], c[0], sr_u, sc_u);
                // dfsim AR_Random emits t_st = 0 on every tile.
                data_out <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0),
                    id: id
                };
            end
        end

    endrule

    rule handle_end_token (configured == CONFIGURED && opened && metaReady && !haveReq[0] && !rg_pending_end_token && !reconfiguring
                           &&& addr_in.body matches tagged Tag_EndToken);
        rg_pending_end_token <= True;
        addr_end_dequeue.send();
    endrule

    rule emit_end_token (configured == CONFIGURED && rg_pending_end_token && !reconfiguring);
        data_out <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: id
        };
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
            return dequeue_addr || addr_end_dequeue;
        endmethod
    endinterface

    interface SendCommit send_data;
        method Action ack();
            if (maybe_channel_inner_stream_end(data_out)) begin
                rg_outputs_end_token_acked[1] <= True;
                rg_pending_end_token <= False;
            end
            if (data_out matches tagged Valid .m &&& m.body matches tagged Tag_Data .*) begin
                send_ack.send();
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, data_out);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        if (configured == CONFIGURED && opened) begin
            // r.close();
            opened <= False;
        end
        rg_pending_end_token <= False;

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
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            // Reset state when config doesn't match (deallocated)
            r[2] <= 0;
            c[2] <= 0;
            haveReq[2] <= False;
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule

interface AW_Linear;
    interface RecvCommit#(ChannelMessageBits) recv_data;

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

// ================== Linear Writer ==================
(* synthesize *)
module mkAW_Linear#(
    Bit#(4) stage_position
)(AW_Linear);

    Wire#(ChannelMessage) data_in <- mkWire;   
    PulseWire input_used <- mkPulseWire;
    // Separate dequeue pulse for the End token, OR'd into accept() below.
    // Sharing input_used with `compute` would make the two rules conflict, and
    // compute wins; that is survivable only while `doneWriting` is guaranteed
    // to gate compute off exactly when the End arrives. If the stream ever ends
    // short of tensor_shape's tile count, compute stays enabled and the End
    // would never be consumed.
    PulseWire data_end_dequeue <- mkPulseWire;

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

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

    `ifndef SYNTHESIS
    Reg#(File)                      fh            <- mkRegU();
    `endif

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
        `ifndef SYNTHESIS
        String mode = append_mode ? "a" : "w";
        let f <- $fopen(pathForId(file_path_id), mode);
        // No valid output path (unmapped file_path_id / -1 sentinel): skip
        // writing instead of $fatal. The writer still drains its input; the
        // $fdisplay/$fclose below are guarded on `fh != InvalidFile`.
        fh         <= f;
        `endif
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
        if (data_in.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple);
            let st = tpl_2(inner_tuple);
            let t_st = tpl_3(inner_tuple);
            if (data matches tagged Tag_Tile .tile) begin
                `ifndef SYNTHESIS
                if (fh != InvalidFile) $fdisplay(fh, "%064h", tile);  // write 256b as hex, 1 line
                `endif
                input_used.send();
                seen <= seen + 1;

                let t <- get_time();
                `AW_TRACE_DISPLAY(("[AW_TRACE CC:%0d file_path_id:%0d tensor_shape:%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d st:%0d]",
                    t, file_path_id,
                    tensor_shape[0], tensor_shape[1], tensor_shape[2], tensor_shape[3],
                    tensor_shape[4], tensor_shape[5], tensor_shape[6], tensor_shape[7],
                    st));

                if (seen + 1 == totalNeeded) begin
                    `ifndef SYNTHESIS
                    if (fh != InvalidFile) $fclose(fh);
                    `endif
                    doneWriting <= True;
                    `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AW_Linear: wrote %0d tiles", totalNeeded));
                end
            end
        end

    endrule

    rule handle_end_token (configured == CONFIGURED && !reconfiguring
                           &&& data_in.body matches tagged Tag_EndToken);
        rg_outputs_end_token_acked[1] <= True;
        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("[%0t] AW_Linear ET_ACK: end token received!", $time));
        data_end_dequeue.send();
    endrule

    interface RecvCommit recv_data;
        method Action datain(ChannelMessageBits msg_bits);
            data_in <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return input_used || data_end_dequeue;
        endmethod
    endinterface 

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (opened && configured == CONFIGURED) begin
            `ifndef SYNTHESIS
            if (fh != InvalidFile) $fclose(fh);
            `endif
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AW_Linear .x) begin
            tensor_shape  <= x.tensor_shape;
            file_path_id  <= x.file_path_id;
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule

// ================== Random Writer (pulse-gated, stride-aware) ==================
interface AW_Random;
    interface RecvCommit#(ChannelMessageBits) recv_addr;
    interface RecvCommit#(ChannelMessageBits) recv_data;

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface 

(* synthesize *)
module mkAW_Random#(
    Bit#(4) stage_position
)(AW_Random);

    PulseWire reconfiguring <- mkPulseWire;

    Wire#(ChannelMessage) data_in <- mkWire;
    Wire#(ChannelMessage) addr_in <- mkWire;
    PulseWire data_in_used <- mkPulseWire;
    PulseWire addr_in_used <- mkPulseWire;
    // Separate dequeue pulses for the End tokens, OR'd into accept() below.
    // Reusing data_in_used/addr_in_used here would make the End rules call the
    // same Action method as `run` and so conflict with it, letting bsc drop
    // them whenever `run` is also enabled.
    PulseWire data_end_dequeue <- mkPulseWire;
    PulseWire addr_end_dequeue <- mkPulseWire;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);
    // Per-input End latch: both must be seen before this unit considers
    // itself done -- a single input's End must not finish the write early
    // while the other stream is still in flight. Kept as two separate
    // registers rather than a Vector because each is written by its own
    // rule; sharing one register would make those rules conflict and let
    // bsc drop one of them.
    Reg#(Bool) rg_data_ended <- mkReg(False);
    Reg#(Bool) rg_addr_ended <- mkReg(False);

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
    `ifndef SYNTHESIS
    Reg#(File) fh             <- mkRegU();
    `endif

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
        `ifndef SYNTHESIS
        String mode = append_mode ? "a" : "w";
        let f <- $fopen(pathForId(file_path_id), mode);
        if (f == InvalidFile) $fatal(1, "AW_Random: open %0s failed", pathForId(file_path_id));
        fh         <= f;
        `endif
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
    endrule

    // Combined rule using edit-commit pattern
    //
    // KNOWN LIMITATION: the branches below read addr_in and data_in, which are
    // fed from different input ports. Implicit conditions are not path
    // sensitive, so this rule carries both "written this cycle" conditions and
    // only fires when both ports hold a message on the same cycle -- even
    // though the !haveAddr/haveAddr split is written to alternate between them.
    // It therefore stalls whenever one stream runs dry ahead of the other.
    // Splitting it into a latch-address rule and a consume-data rule (as
    // mkKvCacheWrite does) would fix it; left alone here because mkAW_Random is
    // not reachable from any generated config and has no working test.
    rule run (configured == CONFIGURED && opened && metaReady && !doneWriting && !reconfiguring);
        // Latch next logical address if we don't have one
        if (!haveAddr) begin
            if (addr_in.body matches tagged Tag_Data .inner_tuple) begin
                let data = tpl_1(inner_tuple);
                let st = tpl_2(inner_tuple);
                let t_st = tpl_3(inner_tuple);
                if (data matches tagged Tag_Scalar .addr) begin
                    curAddr  <= unpack(zeroExtend(pack(addr)));
                    haveAddr <= True;
                    blkCount <= 0;
                    addr_in_used.send();
                end
            end
        end

        // Consume tiles for current block
        else if (haveAddr) begin
            if (data_in.body matches tagged Tag_Data .inner_tuple) begin
                let data = tpl_1(inner_tuple);
                let st = tpl_2(inner_tuple);
                let t_st = tpl_3(inner_tuple);
                if (data matches tagged Tag_Tile .tile) begin
                    let row  = blkCount / sc_u;
                    let col  = blkCount % sc_u;

                    let base_u   = toU32(base_addr);
                    UInt#(32) addr_u   = curAddr;
                    let line     = base_u + (addr_u * blkTiles) + (row * sc_u) + col;
                    `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AW_Random: addr=%0d row=%0d col=%0d -> line=%0d", addr_u, row, col, line));
                    `ifndef SYNTHESIS
                    $fwrite(fh, "%h\n", tile);
                    `endif

                    data_in_used.send();
                    seen     <= seen + 1;
                    blkCount <= blkCount + 1;

                    let t <- get_time();
                    `AW_TRACE_DISPLAY(("[AW_TRACE CC:%0d file_path_id:%0d tensor_shape:%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d st:%0d]",
                        t, file_path_id,
                        tensor_shape[0], tensor_shape[1], tensor_shape[2], tensor_shape[3],
                        tensor_shape[4], tensor_shape[5], tensor_shape[6], tensor_shape[7],
                        st));

                    if (blkCount + 1 == blkTiles) begin
                        haveAddr <= False;
                    end

                    if (seen + 1 == totalNeeded) begin
                        `ifndef SYNTHESIS
                        $fclose(fh);
                        `endif
                        doneWriting <= True;
                        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("AW_Random: wrote %0d tiles (blocks of %0d)", totalNeeded, blkTiles));
                    end
                end
            end else begin
                // drop non-matching messages safely
                data_in_used.send();
            end
        end
    endrule

    // The two Ends are latched by separate rules, each with its tag test in
    // the predicate. data_in and addr_in are fed from different input ports,
    // so a single rule reading both wires would carry both "written this
    // cycle" implicit conditions and could only fire when both ports present
    // a message on the same cycle. Whichever stream ended first would then
    // strand the other's End forever: its port goes empty, the combined rule
    // never becomes enabled again, and the unit never reports done.
    rule handle_data_end_token (configured == CONFIGURED && !reconfiguring
                                &&& data_in.body matches tagged Tag_EndToken);
        rg_data_ended <= True;
        data_end_dequeue.send();
    endrule

    rule handle_addr_end_token (configured == CONFIGURED && !reconfiguring
                                &&& addr_in.body matches tagged Tag_EndToken);
        rg_addr_ended <= True;
        addr_end_dequeue.send();
    endrule

    // Only signal done once BOTH streams have delivered their End.
    rule check_fully_ended (rg_data_ended && rg_addr_ended && !reconfiguring);
        rg_outputs_end_token_acked[1] <= True;
    endrule

    interface RecvCommit recv_data;
        method Action datain(ChannelMessageBits msg_bits);
            data_in <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return data_in_used || data_end_dequeue;
        endmethod
    endinterface

    interface RecvCommit recv_addr;
        method Action datain(ChannelMessageBits msg_bits);
            addr_in <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return addr_in_used || addr_end_dequeue;
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (configured == CONFIGURED && opened) begin
            `ifndef SYNTHESIS
            $fclose(fh);
            `endif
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
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            rg_data_ended <= False;
            rg_addr_ended <= False;
        end else begin
            metaReady <= False;
            seen <= 0;
            append_mode <= False;
            haveAddr <= False;
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
            rg_data_ended <= False;
            rg_addr_ended <= False;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule

// ================== KV-cache Write (repeat_count per-head beats) ==================
interface KvCacheWriteUnit;
    interface RecvCommit#(ChannelMessageBits) recv_idx;
    interface RecvCommit#(ChannelMessageBits) recv_seq_len;
    interface RecvCommit#(ChannelMessageBits) recv_wdata;

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

// Writes exactly one tile per request (the just-modified last tile),
// replicated repeat_count times (one write beat per KV head), each at
// base_addr_byte + base_row_addr + head_idx*per_head_stride_byte. Not
// ragged (unlike KvCacheRead) -- dfsim's own KvCacheWrite has no real
// address/timing model to mirror, so this is designed fresh per the
// approved spec. Data stays placeholder (file-written but not
// Ramulator/PMU-backed), matching AW_Linear/AW_Random.
(* synthesize *)
module mkKvCacheWrite#(
    Bit#(4) stage_position
    )(KvCacheWriteUnit);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    Wire#(ChannelMessage) idx_msg <- mkWire;
    Wire#(ChannelMessage) seq_len_msg <- mkWire;
    Wire#(ChannelMessage) wdata_msg <- mkWire;
    PulseWire idx_used <- mkPulseWire;
    PulseWire wdata_used <- mkPulseWire;
    PulseWire idx_end_dequeue <- mkPulseWire;
    PulseWire wdata_end_dequeue <- mkPulseWire;
    // Persistent latches so the unit only reports itself fully done once
    // BOTH the (idx, seq_len) control pair's End AND wdata's End have each
    // been dequeued -- regardless of which of the two independent channels
    // happens to deliver its End first. Without this, wdata's End alone
    // (gated only on !have_request, which is also true transiently *between*
    // requests) could mark the whole unit done while idx/seq_len's own End
    // is still outstanding upstream, and a subsequent reconfigure would
    // strand that unconsumed End token forever.
    Reg#(Bool) rg_control_ended <- mkReg(False);
    Reg#(Bool) rg_wdata_ended <- mkReg(False);

    Reg#(UInt#(64)) row_offset <- mkReg(0);
    Reg#(UInt#(8))  repeat_count <- mkReg(1);
    Reg#(Int#(32))  file_path_id <- mkReg(0);
    Reg#(UInt#(32)) base_addr_byte <- mkReg(0);
    Reg#(UInt#(32)) per_head_stride_byte <- mkReg(0);

    Reg#(Bool)      opened <- mkReg(False);
    Reg#(Bool)      have_request <- mkReg(False);
    Reg#(UInt#(32)) base_row_addr <- mkReg(0);
    Reg#(UInt#(8))  head_idx <- mkReg(0);

    `ifndef SYNTHESIS
    Reg#(File) fh <- mkRegU();
    `endif

    rule init (!opened && configured == CONFIGURED && !reconfiguring);
        `ifndef SYNTHESIS
        let f <- $fopen(pathForId(file_path_id), "w");
        fh <= f;
        `endif
        opened <= True;
    endrule

    rule start_request (configured == CONFIGURED && opened && !have_request && !reconfiguring
                         &&& idx_msg.body matches tagged Tag_Data .idx_tuple
                         &&& seq_len_msg.body matches tagged Tag_Data .seq_tuple);
        let idx_data = tpl_1(idx_tuple);
        let seq_data = tpl_1(seq_tuple);
        // See mkKvCacheRead's start_request: real producers wrap a scalar
        // index as a resize()'d Tag_Tile, never Tag_Scalar.
        if (idx_data matches tagged Tag_Tile .idx_t &&& seq_data matches tagged Tag_Tile .seq_t) begin
            UInt#(32) idx_v = unpack(truncate(idx_t));
            UInt#(32) seq_v = unpack(truncate(seq_t));
            UInt#(32) last_tile_pos = (seq_v == 0) ? 0 : seq_v - 1;
            base_row_addr <= (idx_v * truncate(row_offset)) + last_tile_pos;
            head_idx <= 0;
            have_request <= True;
            idx_used.send();
        end
    endrule

    rule write_head (configured == CONFIGURED && opened && have_request && !reconfiguring
                      &&& wdata_msg.body matches tagged Tag_Data .w_tuple);
        let w_data = tpl_1(w_tuple); let w_st = tpl_2(w_tuple); let w_tst = tpl_3(w_tuple);
        if (w_data matches tagged Tag_Tile .tile) begin
            UInt#(32) line = base_addr_byte + base_row_addr + (extend(head_idx) * per_head_stride_byte);
            `ifndef SYNTHESIS
            if (fh != InvalidFile) $fwrite(fh, "%h\n", tile);
            `AW_TRACE_DISPLAY(("[KV_WRITE head=%0d line=%0d file_path_id=%0d]", head_idx, line, file_path_id));
            `endif
            wdata_used.send();
            // Ack the end token only once the write it belongs to has ACTUALLY
            // committed -- i.e. right here, on the same cycle wdata_used fires --
            // not when the flit was merely presented on recv_wdata.datain.
            // `write_head` needs `have_request`, which start_request only sets a
            // cycle after a matching (idx, seq_len) pair lands on two *other*
            // channels, so the final wdata flit routinely shows up while
            // have_request is still False. Acking on presentation would let
            // offchip_write_credit_wanted() drop before that write ever happened,
            // so the arbiter could stop granting write credit and the last KV tile
            // would be silently dropped (wdata_msg is a plain Wire -- unread, it is
            // simply gone).
        end
    endrule

    rule handle_control_end_tokens (configured == CONFIGURED && opened && !have_request && !reconfiguring
                                    &&& idx_msg.body matches tagged Tag_EndToken
                                    &&& seq_len_msg.body matches tagged Tag_EndToken);
        idx_end_dequeue.send();
        rg_control_ended <= True;
    endrule

    rule handle_wdata_end_token (configured == CONFIGURED && opened && !have_request && !reconfiguring
                                 &&& wdata_msg.body matches tagged Tag_EndToken);
        wdata_end_dequeue.send();
        rg_wdata_ended <= True;
    endrule

    // Only report the whole unit done once BOTH the control pair's End and
    // wdata's End have each actually been dequeued -- see rg_control_ended /
    // rg_wdata_ended above for why neither one alone is sufficient.
    rule check_fully_ended (rg_control_ended && rg_wdata_ended && !reconfiguring);
        rg_outputs_end_token_acked[1] <= True;
    endrule

    (* no_implicit_conditions *)
    rule advance_head (wdata_used && !reconfiguring);
        if (head_idx + 1 == repeat_count) begin
            have_request <= False;
            head_idx <= 0;
        end else begin
            head_idx <= head_idx + 1;
        end
    endrule

    interface RecvCommit recv_idx;
        method Action datain(ChannelMessageBits msg_bits);
            idx_msg <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return idx_used || idx_end_dequeue;
        endmethod
    endinterface

    interface RecvCommit recv_seq_len;
        method Action datain(ChannelMessageBits msg_bits);
            seq_len_msg <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return idx_used || idx_end_dequeue;
        endmethod
    endinterface

    interface RecvCommit recv_wdata;
        method Action datain(ChannelMessageBits msg_bits);
            // No end-token ack here on purpose -- see `write_head`, which acks on
            // the cycle the write it belongs to actually commits.
            wdata_msg <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return wdata_used || wdata_end_dequeue;
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config);
        reconfiguring.send();
        if (opened && configured == CONFIGURED) begin
            `ifndef SYNTHESIS
            if (fh != InvalidFile) $fclose(fh);
            `endif
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_KVWrite .x) begin
            row_offset <= x.row_offset;
            repeat_count <= x.repeat_count;
            file_path_id <= x.file_path_id;
            base_addr_byte <= x.base_addr_byte;
            per_head_stride_byte <= x.per_head_stride_byte;
            have_request <= False;
            head_idx <= 0;
            rg_control_ended <= False;
            rg_wdata_ended <= False;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_control_ended <= False;
            rg_wdata_ended <= False;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule

// ================== SelectGen child (stub) ==================

interface SelectGen;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkSelectGen#(
    Bit#(4) stage_position
  )(SelectGen);

    PulseWire reconfiguring <- mkPulseWire;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Int#(32))  file_path_id <- mkReg(0);

    Wire#(Maybe#(Int#(32))) nextIdxStaged <- mkDWire(tagged Invalid);
    Reg#(Int#(32)) nextIdx <- mkReg(0);
    Reg#(GlobalPortID) id <- mkRegU;
    Reg#(Bool) rg_pending_end_token <- mkReg(False);

    // inlined file reading state
    Reg#(Vector#(64, UInt#(128))) tables <- mkReg(replicate(0));
    Reg#(Bool)     loading  <- mkConfigReg(False);
    Reg#(Bool)     loaded   <- mkConfigReg(False);
    Reg#(UInt#(7)) li       <- mkReg(0);
    Reg#(File)     fh       <- mkRegU;
    Reg#(Int#(32)) numLines <- mkConfigReg(0);

    function UInt#(32) prodActive(Vector#(8, UInt#(32)) ts);
        UInt#(32) p = 1;
        for (Integer d=0; d<8; d=d+1)
            if (ts[d] != 0) p = p * ts[d];
        return p;
    endfunction

    function ActionValue#(Tuple2#(Bool, UInt#(128))) scanHex128(File f);
        actionvalue
            Bit#(128) acc = 0;
            Int#(32) c0 <- $fgetc(f);
            let rv = tuple2(False, 0);
            if (c0 != -1) begin
                Bit#(8) c = truncate(pack(c0));
                Bit#(4) h =
                    (c >= 8'h30 && c <= 8'h39) ? truncate(c - 8'h30) :
                    (c >= 8'h41 && c <= 8'h46) ? truncate(c - 8'h41 + 8'd10) :
                    (c >= 8'h61 && c <= 8'h66) ? truncate(c - 8'h61 + 8'd10) : 4'h0;
                acc = (acc << 4) | zeroExtend(h);
                for (Integer k = 1; k < 32; k = k + 1) begin
                    Int#(32) ci <- $fgetc(f);
                    if (ci != -1) begin
                        Bit#(8) cc = truncate(pack(ci));
                        Bit#(4) hh =
                            (cc >= 8'h30 && cc <= 8'h39) ? truncate(cc - 8'h30) :
                            (cc >= 8'h41 && cc <= 8'h46) ? truncate(cc - 8'h41 + 8'd10) :
                            (cc >= 8'h61 && cc <= 8'h66) ? truncate(cc - 8'h61 + 8'd10) : 4'h0;
                        acc = (acc << 4) | zeroExtend(hh);
                    end
                end
                Int#(32) cr <- $fgetc(f);
                if (cr == 13) begin Int#(32) _lf <- $fgetc(f); end
                rv = tuple2(True, unpack(acc));
            end
            return rv;
        endactionvalue
    endfunction

    rule kick_open (!loading && !loaded && !reconfiguring && configured == CONFIGURED);
        File f <- $fopen(pathForId(file_path_id), "r");
        if (f == InvalidFile) $fatal(1, "SELECTGEN: cannot open %0s", pathForId(file_path_id));
        fh      <= f;
        li      <= 0;
        loading <= True;
        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("SELECTGEN: opened selector file id=%0d, numLines=%0d", file_path_id, numLines));
    endrule

    rule do_load (loading);
        let r <- scanHex128(fh);
        if (!tpl_1(r) || li == unpack(truncate(pack(numLines - 1)))) begin
            if (tpl_1(r)) begin
                Vector#(64, UInt#(128)) t = tables;
                t[li] = tpl_2(r);
                tables <= t;
            end
            $fclose(fh);
            loading <= False;
            loaded  <= True;
        end else begin
            Vector#(64, UInt#(128)) t = tables;
            t[li] = tpl_2(r);
            tables <= t;
            li <= li + 1;
        end
    endrule

    rule stream (loaded && nextIdx < numLines && !reconfiguring && configured == CONFIGURED);
        let sel128 = tables[nextIdx];
        Bit#(256) tile = zeroExtend(pack(sel128));
        Int#(32) lastIdx = numLines - 1;
        StopToken st = (nextIdx == lastIdx) ? 3 : 2;
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0),
            id: id
        };
        nextIdxStaged <= tagged Valid (nextIdx + 1);
        if (nextIdx == lastIdx) begin
            rg_pending_end_token <= True;
        end
    endrule

    rule unload_when_done (loaded && nextIdx == numLines && !reconfiguring && configured == CONFIGURED);
        loaded <= False;
    endrule

    rule emit_end_token (configured == CONFIGURED && rg_pending_end_token && !reconfiguring);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: id
        };
    endrule

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        if (loading) begin
            $fclose(fh);
        end
        loading <= False;
        loaded  <= False;

        ConfiguredState new_state = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_SelectGen .x) begin
            tensor_shape <= x.tensor_shape;
            file_path_id <= x.file_path_id;
            numLines <= unpack(pack(prodActive(x.tensor_shape)));
            nextIdx <= 0;
            rg_pending_end_token <= False;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
            new_state = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= new_state;
    endmethod

    interface SendCommit send;
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod

        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
                rg_pending_end_token <= False;
            end
            if (nextIdxStaged matches tagged Valid .v) begin
                nextIdx <= v;
            end
        endmethod
    endinterface

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule

// ================== MetaDataGen child (stub) ==================

// TODO: Tensor shape affects stop tokens in theory! If we have more than just a Batch dim. 
interface MetaDataGen;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkMetaDataGen#(
    Bit#(4) stage_position
  )(MetaDataGen);

    PulseWire reconfiguring <- mkPulseWire;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Int#(32))  file_path_id <- mkReg(0);
    Reg#(Int#(32))  numLines     <- mkConfigReg(0);

    // The element count is the config's tensor_shape, not the table size.
    // Identical to mkSelectGen's prodActive; this stub had it hardcoded to 64.
    function UInt#(32) prodActive(Vector#(8, UInt#(32)) ts);
        UInt#(32) p = 1;
        for (Integer d=0; d<8; d=d+1)
            if (ts[d] != 0) p = p * ts[d];
        return p;
    endfunction

    Wire#(Maybe#(Int#(32))) nextIdxStaged <- mkDWire(tagged Invalid);
    Reg#(Int#(32)) nextIdx <- mkReg(0);
    Reg#(Bool) opened <- mkReg(False);
    Reg#(GlobalPortID) id <- mkRegU;
    Reg#(Bool) rg_pending_end_token <- mkReg(False);

    // file-backed metadata reader
    MetaDataGenReader r <- mkMetaDataGenReader();

    rule kick_open (!opened && !reconfiguring && configured == CONFIGURED);
        r.open(pathForId(file_path_id));
        // Don't reset nextIdx here - it should be set by set_new_config
        opened <= True;
        `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("METADATAGEN: opened metadata file id=%0d, resuming at nextIdx=%0d", file_path_id, nextIdx));
    endrule

    // read once, emit once
    rule stream (opened && r.ready() && nextIdx < numLines && !reconfiguring && configured == CONFIGURED);
        let sel128 <- r.read(nextIdx);
        Bit#(256) tile = zeroExtend(pack(sel128));
        Int#(32) lastIdx = numLines - 1;
        // Same levels as mkSelectGen. mkKvCacheRead latches this as `req_st` and
        // emits `st + req_st + 1`, so one extra level here becomes one extra level
        // on the KV read's output and trips BinaryMap's st1 != st2 against the
        // partner operand. This stub emitted 4/3; SelectGen emits 3/2, which is
        // what the layer drained with while MetaDataGen was mis-tagged as SelectGen.
        StopToken st = (nextIdx == lastIdx) ? 3 : 2;
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0),
            id: id
        };
        nextIdxStaged <= tagged Valid (nextIdx + 1);
        if (nextIdx == lastIdx) begin
            rg_pending_end_token <= True;
        end
    endrule

    rule close_when_done (opened && nextIdx == numLines && !reconfiguring && configured == CONFIGURED);
        r.close();
        opened <= False;
    endrule

    rule emit_end_token (configured == CONFIGURED && rg_pending_end_token && !reconfiguring);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: id
        };
    endrule

    interface SendCommit send;
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod

        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
                rg_pending_end_token <= False;
            end
            if (nextIdxStaged matches tagged Valid .v) begin
                nextIdx <= v;
            end
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        if (configured == CONFIGURED && opened) begin
            r.close();
            opened <= False;
        end

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_MetaDataGen .x) begin
            let n = prodActive(x.tensor_shape);
            if (n > 64)
                $fatal(1, "METADATAGEN: tensor_shape needs %0d entries but the table holds 64 (file id=%0d)",
                       n, x.file_path_id);
            tensor_shape <= x.tensor_shape;
            file_path_id <= x.file_path_id;
            numLines <= unpack(pack(n));
            nextIdx <= 0;
            rg_pending_end_token <= False;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            id <= GlobalPortID { sid: sid, pid: x.output_idx };
        end else begin
            // Reset state when config doesn't match (deallocated)
            nextIdx <= 0;
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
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
            tagged Tag_KVRead .x: return KVRead_Selected;
            tagged Tag_KVWrite .x: return KVWrite_Selected;
            tagged Tag_AR_Const .x: return AR_Const_Selected;
        endcase
    end else begin 
        return None_Selected;
    end
endfunction 

// ================== Top-level wrapper ==================
interface ReconfigurableIOUnit_IFC;
    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
    method Bool all_outputs_end_token_dequeued();
    method Bool offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted();
    method Action offchip_read_credit_grant(Bool g);
    method Action offchip_write_credit_grant(Bool g);
endinterface

module mkReconfigurableIOUnit#(
Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) inputs,
Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs,
Reg#(Maybe#(GlobalPortID)) my_id,
Bit#(4) id
) (ReconfigurableIOUnit_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    Wire#(Bool) oc_rd_grant <- mkDWire(False);
    Wire#(Bool) oc_wr_grant <- mkDWire(False);
    Reg#(SelectedIOUnit) rg_selected <- mkConfigReg(None_Selected);

    let ar_linear <- mkAR_Linear(id);
    let ar_dynamic <- mkAR_Dynamic(id);
    let ar_random <- mkAR_Random(id);
    let aw_linear <- mkAW_Linear(id);
    let aw_random <- mkAW_Random(id);
    let select_gen <- mkSelectGen(id);
    let meta_data_gen <- mkMetaDataGen(id);
    let kv_read <- mkKvCacheRead(id);
    let kv_write <- mkKvCacheWrite(id);
    let ar_const <- mkAR_Const(id);

    Reg#(Vector#(NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_OUTPUTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    Reg#(Bool) rg_backpressured <- mkConfigReg(False);
    Reg#(Bool) rg_wr_backpressured <- mkConfigReg(False);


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
            if (oc_wr_grant) begin
                aw_linear.recv_data.datain(pack(v));
                aw_random.recv_addr.datain(pack(v));
                kv_write.recv_idx.datain(pack(v));
            end
            ar_dynamic.recv_pulse.datain(pack(v));
            ar_random.recv_addr.datain(pack(v));
            kv_read.recv_idx.datain(pack(v));
        end
        if (demuxed_inputs[1] matches tagged Valid .v) begin
            if (oc_wr_grant) begin
                aw_random.recv_data.datain(pack(v));
                kv_write.recv_seq_len.datain(pack(v));
            end
            kv_read.recv_seq_len.datain(pack(v));
        end
        if (demuxed_inputs[2] matches tagged Valid .v) begin
            if (oc_wr_grant) kv_write.recv_wdata.datain(pack(v));
        end

        Bool wr_bp = (rg_selected == AW_Linear_Selected || rg_selected == AW_Random_Selected)
                     && !isValid(demuxed_inputs[0]);
        rg_wr_backpressured <= wr_bp;

`ifndef SYNTHESIS
        if (demuxed_inputs[0] matches tagged Valid .dv &&& dv.body matches tagged Tag_EndToken)
            $display("ETTRACE IOU_DEMUX0 unit=%0d EndToken visible, grant=%0d",
                id, pack(oc_wr_grant));
`endif
    endrule

`ifndef SYNTHESIS
    // Locating where a trailing end token stops before reaching a configured
    // AW_Linear. Split in two: reading inputs[0].first imposes a notEmpty
    // implicit condition on its whole rule, which would hide the empty case.
    Reg#(Bit#(32)) dbg_et_ctr <- mkReg(0);
    rule dbg_aw_et_flags (rg_selected == AW_Linear_Selected
                          && !aw_linear.all_outputs_end_token_dequeued());
        dbg_et_ctr <= dbg_et_ctr + 1;
        if (dbg_et_ctr[7:0] == 0)
            $display("ETTRACE AW_STUCK unit=%0d in0_ne=%0d grant=%0d wr_bp=%0d sel0_valid=%0d",
                id, pack(inputs[0].notEmpty), pack(oc_wr_grant),
                pack(rg_wr_backpressured), pack(isValid(input_selector[0])));
    endrule

    rule dbg_aw_et_head (rg_selected == AW_Linear_Selected
                         && !aw_linear.all_outputs_end_token_dequeued()
                         && inputs[0].notEmpty
                         && dbg_et_ctr[7:0] == 0);
        ChannelMessage head = unpack(inputs[0].first);
        $display("ETTRACE AW_STUCK_HEAD unit=%0d ", id, fshow(head));
    endrule
`endif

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
            else if (kv_read.send_data.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), kv_read.send_data.ack);
            end 
            else if (ar_const.send_data.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(pack(v), ar_const.send_data.ack);
            end
        end
        return r;
    endfunction


    function Bool notForUnit(Integer idx);
        Bool r = True;
        if (inputs[idx].notEmpty) begin
            ChannelMessage cm_idx = unpack(inputs[idx].first);
            // A message claimable by a configured operator is either Tag_Data
            // or Tag_EndToken -- both must be excluded from generic passthrough
            // when some operator's input_selector claims this physical port,
            // otherwise a lane's own end token (which has no data tuple to
            // match against) falls through to the passthrough branch below and
            // gets duplicated onward in addition to being consumed here.
            Bool claimable_tag = case (cm_idx.body) matches
                tagged Tag_Data .*: True;
                tagged Tag_EndToken: True;
                default: False;
            endcase;
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (
                    input_selector[i] matches tagged Valid .v &&&
                    v == fromInteger(idx)
                    &&& claimable_tag
                    &&& isValid(my_id)
                    &&& cm_idx.id.sid == my_id.Valid.sid
                    )
                    begin
                    r = False;
                end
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

        Bool bp = False;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            if (inputs[i].notEmpty) begin
                Bool not_for_unit_i = notForUnit(i);
                ChannelMessage cm_i = unpack(inputs[i].first);
                if (not_for_unit_i &&& outputs[i].notFull &&&
                    cm_i.body matches tagged Tag_Data .inner_tuple &&& isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid) begin
                    let {inner_data, st, t_st} = inner_tuple;
                    let next_tuple = tuple3(inner_data, st, t_st);
                    let to_enq = pack(ChannelMessage {
                        body: tagged Tag_Data next_tuple,
                        id: cm_i.id
                    });
                    outputs[i].enq(to_enq);
                    passed_through[i] <= True;
                end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_outputs_standard_order[v] matches tagged Valid {.out, .ack} &&& oc_rd_grant) begin
                    ack();
                    outputs[i].enq(out);
                end else if (not_for_unit_i &&& outputs[i].notFull) begin
                    outputs[i].enq(inputs[i].first);
                    passed_through[i] <= True;
                end
            end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_outputs_standard_order[v] matches tagged Valid {.out, .ack} &&& oc_rd_grant) begin
                ack();
                outputs[i].enq(out);
            end

            if (sel_inverse[i] matches tagged Valid .v &&&
                unit_outputs_standard_order[v] matches tagged Valid .* &&&
                !outputs[i].notFull)
                bp = True;
        end 
        rg_backpressured <= bp;
    endrule 

    // (* no_implicit_conditions *)
    rule dequeue_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Bool) deq_from = replicate(False);

        // 1. Collect all dequeue signals
        deq_from[0] =
            ar_dynamic.recv_pulse.accept ||
            ar_random.recv_addr.accept ||
            aw_linear.recv_data.accept ||
            aw_random.recv_addr.accept ||
            kv_read.recv_idx.accept ||
            kv_write.recv_idx.accept
            ;
        // Add deq_from[1] with second outputs of the units (if existent)
        // TODO: deq_from[1]
        deq_from[1] =
            aw_random.recv_data.accept ||
            kv_read.recv_seq_len.accept ||
            kv_write.recv_seq_len.accept
            ;
        deq_from[2] =
            kv_write.recv_wdata.accept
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


    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
        reconfiguring.send();
        rg_selected <= get_selected_io(cfg);
        
        if (cfg matches tagged Valid .v) begin 
            let {input_indices, output_indices} = decodeIOUnitIndices(v);
            input_selector <= input_indices;
            output_selector <= output_indices;
        end else begin 
            input_selector <= replicate(tagged Invalid);
            output_selector <= replicate(tagged Invalid);
        end 

        ar_linear.set_new_config(cfg, sid);
        ar_dynamic.set_new_config(cfg, sid);
        ar_random.set_new_config(cfg, sid);
        aw_linear.set_new_config(cfg);
        aw_random.set_new_config(cfg);
        select_gen.set_new_config(cfg, sid);
        meta_data_gen.set_new_config(cfg, sid);
        kv_read.set_new_config(cfg, sid);
        kv_write.set_new_config(cfg);
        ar_const.set_new_config(cfg, sid);
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return ar_linear.all_outputs_end_token_dequeued()
            && ar_dynamic.all_outputs_end_token_dequeued()
            && ar_random.all_outputs_end_token_dequeued()
            && aw_linear.all_outputs_end_token_dequeued()
            && aw_random.all_outputs_end_token_dequeued()
            && select_gen.all_outputs_end_token_dequeued()
            && meta_data_gen.all_outputs_end_token_dequeued()
            && kv_read.all_outputs_end_token_dequeued()
            && kv_write.all_outputs_end_token_dequeued()
            && ar_const.all_outputs_end_token_dequeued();
    endmethod

    method Bool offchip_read_credit_wanted();
        Bool not_done = False;
        case (rg_selected)
            AR_Linear_Selected:   not_done = !ar_linear.all_outputs_end_token_dequeued();
            AR_Dynamic_Selected:  not_done = !ar_dynamic.all_outputs_end_token_dequeued();
            AR_Random_Selected:   not_done = !ar_random.all_outputs_end_token_dequeued();
            SelectGen_Selected:   not_done = !select_gen.all_outputs_end_token_dequeued();
            MetaDataGen_Selected: not_done = !meta_data_gen.all_outputs_end_token_dequeued();
            KVRead_Selected:      not_done = !kv_read.all_outputs_end_token_dequeued();
            AR_Const_Selected:    not_done = !ar_const.all_outputs_end_token_dequeued();
        endcase
        return not_done && !rg_backpressured;
    endmethod

    method Bool offchip_write_credit_wanted();
        Bool not_done = False;
        case (rg_selected)
            AW_Linear_Selected: not_done = !aw_linear.all_outputs_end_token_dequeued();
            AW_Random_Selected: not_done = !aw_random.all_outputs_end_token_dequeued();
            KVWrite_Selected:   not_done = !kv_write.all_outputs_end_token_dequeued();
        endcase
        return not_done && !rg_wr_backpressured;
    endmethod

    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant <= g;
    endmethod

    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant <= g;
    endmethod

endmodule
