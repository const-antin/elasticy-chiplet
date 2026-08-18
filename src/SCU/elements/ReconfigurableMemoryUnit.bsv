package ReconfigurableMemoryUnit;

import Vector::*;
import GetPut::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Configs::*;
import PMUTypes::*;
import BSV_PMU::*;
import ConfigReg::*;

`include "DebugFlags.bsv"

typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

interface MemoryUnit;
    method Action set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) pmu_out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) pmu_out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  pmu_out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      pmu_out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  pmu_out_req_data;

    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) pmu_in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) pmu_in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  pmu_in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      pmu_in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  pmu_in_req_data;

    interface Get#(PMUNocBits) pmu_noc_out;
    interface Put#(PMUNocBits) pmu_noc_in;

    method Action print_stats();
    method Bool offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);

endinterface

module mkMemoryUnit#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) input_fifos,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) output_fifos,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Int#(32) x,
    Int#(32) y,
    Bit#(4) stage_position,
    FIFOF#(ChannelMessageBits) neighbor_in,
    FIFOF#(ChannelMessageBits) neighbor_out,
    Vector#(NUM_DIRS, Bool) neighbor_flags
) (MemoryUnit);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(UInt#(TLog#(NUM_PORTS))) rg_data_in_idx   <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_token_in_idx  <- mkReg(1);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_token_out_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_data_out_idx  <- mkReg(1);

    PulseWire reconfiguring <- mkPulseWire;
    // Storage-limit chunk accounting. Single-writer canonicalization: the
    // dequeue rules and set_new_config only pulse events, and canon_rank_count
    // is the sole writer of rank_count_r. (The previous CReg shared between the
    // two conflict_free dequeue rules raced: dequeue_and_pass's unconditional
    // port-2 writeback could shadow dequeue_data_tile's port-3 increment -- or
    // lose a same-cycle decrement -- whenever both rules fired in one cycle,
    // silently corrupting the storage-limit count.)
    Reg#(Int#(32)) rank_count_r <- mkConfigReg(0);
    PulseWire pw_rank_inc   <- mkPulseWire;
    PulseWire pw_rank_dec   <- mkPulseWire;
    PulseWire pw_rank_reset <- mkPulseWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_rank_count;
        if (pw_rank_reset)
            rank_count_r <= 0;
        else
            rank_count_r <= rank_count_r + (pw_rank_inc ? 1 : 0) - (pw_rank_dec ? 1 : 0);
    endrule
    Reg#(UInt#(32)) storage_limit <- mkConfigReg(0);
    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Maybe#(StopToken)) rg_accum_rank <- mkReg(tagged Invalid);
    // Release-on-end-token counts its single chunk once, whether it was closed by a
    // max-rank stop token, by the trailing end token, or by both. Rearms per stream
    // when the chunk is released, so back-to-back streams each get counted.
    // Pulsed rather than written directly: dequeue_data_tile (set) and
    // dequeue_and_pass (clear) are conflict_free and must share no state.
    Reg#(Bool) rg_release_counted <- mkConfigReg(False);
    PulseWire pw_release_counted_set <- mkPulseWire;
    PulseWire pw_release_counted_clr <- mkPulseWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_release_counted;
        if (pw_release_counted_clr)
            rg_release_counted <= False;
        else if (pw_release_counted_set)
            rg_release_counted <= True;
    endrule
    Reg#(Bool) rg_data_end_token_acked[2] <- mkCReg(2, True);
    Reg#(Bool) rg_ref_end_token_acked[2] <- mkCReg(2, True);

    Reg#(UInt#(8)) rg_self_loop_repeat <- mkReg(0);
    Reg#(UInt#(8)) rg_self_loop_counter <- mkReg(0);
    Reg#(Bool) rg_self_loop_active <- mkReg(False);
    Reg#(Bool) rg_self_loop_promotes <- mkReg(True);
    Reg#(ChannelMessageBits) rg_self_loop_token <- mkRegU;

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    BSV_PMU_IFC pmu <- mkBSV_PMU(
        unpack(truncate(pack(x))), unpack(truncate(pack(y))), neighbor_flags, stage_position);

    rule drive_pmu_credit_grants;
        pmu.offchip_read_credit_grant(oc_rd_grant_w);
        pmu.offchip_write_credit_grant(oc_wr_grant_w);
    endrule

    function Bool isMyTile(ChannelMessage cm);
        if (cm.body matches tagged Tag_Inner {.d, .st, .*}
            &&& isValid(my_id)
            &&& cm.id.sid == fromMaybe(?, my_id).sid
            &&& d matches tagged Tag_Tile .t)
            return True;
        else
            return False;
    endfunction

    function Bool isMyRef(ChannelMessage cm);
        if (cm.body matches tagged Tag_Inner {.d, .st, .*}
            &&& isValid(my_id)
            &&& cm.id.sid == fromMaybe(?, my_id).sid
            &&& d matches tagged Tag_Ref .r)
            return True;
        else
            return False;
    endfunction

    // The end token is now a standalone Tag_EndToken message trailing the last
    // element. It carries no inner Data, so it cannot say whether it belongs to the
    // tile stream or the ref stream -- only the port it arrived on can. Without this
    // the ET matches neither isMyTile nor isMyRef, falls into the passthrough arm of
    // dequeue_and_pass, and is forwarded straight out without ever reaching the PMU.
    function Bool isMyEndToken(ChannelMessage cm);
        if (cm.body matches tagged Tag_EndToken
            &&& isValid(my_id)
            &&& cm.id.sid == fromMaybe(?, my_id).sid)
            return True;
        else
            return False;
    endfunction

    // ================================================================
    // Data_in: present data to PMU (fires first)
    // ================================================================

    rule attach_inputs if (!reconfiguring);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            let is_for_ref_in = configured == CONFIGURED && (fromInteger(i) == rg_token_in_idx &&& input_fifos[i].notEmpty &&& isMyRef(unpack(input_fifos[i].first)));
            let is_for_tile_in = configured == CONFIGURED && (fromInteger(i) == rg_data_in_idx &&& input_fifos[i].notEmpty &&& isMyTile(unpack(input_fifos[i].first)));
            // Standalone end tokens are classified by PORT, not by body.
            let is_for_ref_et = configured == CONFIGURED && (fromInteger(i) == rg_token_in_idx &&& input_fifos[i].notEmpty &&& isMyEndToken(unpack(input_fifos[i].first)));
            let is_for_tile_et = configured == CONFIGURED && (fromInteger(i) == rg_data_in_idx &&& input_fifos[i].notEmpty &&& isMyEndToken(unpack(input_fifos[i].first)));

            let has_ref_out = (fromInteger(i) == rg_token_out_idx &&& output_fifos[i].notFull);
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull);

            if (rg_self_loop_active && configured == CONFIGURED && fromInteger(i) == rg_token_in_idx) begin
                ChannelMessage cm = unpack(rg_self_loop_token);
                if (cm.body matches tagged Tag_Inner {.inner_data, .st, .t_st}
                    &&& inner_data matches tagged Tag_Ref {.addr, .old_dealloc}) begin
                    Bool is_last = (rg_self_loop_counter == rg_self_loop_repeat - 1);
                    Data new_data = tagged Tag_Ref tuple2(addr, is_last);
                    StopToken new_st = is_last ? (rg_self_loop_promotes ? st + 1 : st) : 0;
                    ChannelMessage new_cm = ChannelMessage {
                        body: tagged Tag_Inner tuple3(new_data, new_st, t_st),
                        id: cm.id
                    };
                    pmu.token_in.datain(pack(new_cm));
                end
            end else if (is_for_ref_in || is_for_ref_et) begin 
                pmu.token_in.datain(input_fifos[i].first);
            end else if (is_for_tile_et) begin
                // Not gated on the storage limit: the end token stores nothing, and
                // holding it back would strand the chunk it is supposed to close.
                pmu.data_in.datain(input_fifos[i].first);
            end else if (is_for_tile_in && rank_count_r <= unpack(zeroExtend(pack(storage_limit)))) begin 
                pmu.data_in.datain(input_fifos[i].first);
            end
        end 
    endrule 

    // ================================================================
    // Dequeue data tile: separated from dequeue_and_pass so that
    // token-in / data-out / token-out implicit guards cannot block
    // the data FIFO dequeue. Storage accounting is pulsed to
    // canon_rank_count rather than written here, so the two
    // conflict_free rules share no state.
    // ================================================================
    (* conflict_free = "dequeue_data_tile, dequeue_and_pass" *)
    rule dequeue_data_tile if (!reconfiguring && configured == CONFIGURED && pmu.data_in.accept);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (fromInteger(i) == rg_data_in_idx
                && input_fifos[i].notEmpty
                && (isMyTile(unpack(input_fifos[i].first))
                    || isMyEndToken(unpack(input_fifos[i].first)))) begin
                ChannelMessage cm = unpack(input_fifos[i].first);
                // Chunk boundary for storage accounting. Normally st >= rank. A
                // blocking (sentinel-rank, release-on-end-token) bufferize is one
                // single chunk that closes on EITHER trigger -- and since its rank
                // IS maxBound, "st >= rank" is exactly the max-rank stop token arm,
                // so the two arms are just OR'd. rg_release_counted keeps a stream
                // that carries both signals from being counted twice.
                Bool is_et = isMyEndToken(cm);
                Bool boundary = False;
                StopToken cm_st = 0;
                if (cm.body matches tagged Tag_Inner {.inner_data, .st, .*}) begin
                    cm_st = st;
                    boundary = (st >= rank);
                end
                if (isReleaseOnEndTokenRank(rank)) begin
                    boundary = (boundary || is_et) && !rg_release_counted;
                    if (boundary)
                        pw_release_counted_set.send();
                end else if (is_et) begin
                    // Rank-based modes already counted their final chunk on the last
                    // tile; the trailing end token closes nothing extra.
                    boundary = False;
                end
                if (boundary) begin
                    Bool is_accum_fill = False;
                    if (rg_accum_rank matches tagged Valid .ar &&& cm_st <= ar)
                        is_accum_fill = True;
                    if (!is_accum_fill)
                        pw_rank_inc.send();
                end
                input_fifos[i].deq;
            end
        end
    endrule

    rule dequeue_and_pass if (!reconfiguring);
        Bool dec_rank = False;

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            let is_for_ref_in = configured == CONFIGURED && (fromInteger(i) == rg_token_in_idx &&& input_fifos[i].notEmpty
                                 &&& (isMyRef(unpack(input_fifos[i].first))
                                      || isMyEndToken(unpack(input_fifos[i].first))));
            Bool is_data_in_port = configured == CONFIGURED && (fromInteger(i) == rg_data_in_idx);

            let has_ref_out = (fromInteger(i) == rg_token_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.token_out.dataout));
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.data_out.dataout));

            let self_loop_ref_in = rg_self_loop_active && configured == CONFIGURED && fromInteger(i) == rg_token_in_idx;

            if (self_loop_ref_in || is_for_ref_in || is_data_in_port || has_ref_out || has_tile_out) begin 

                if (self_loop_ref_in && pmu.token_in.accept) begin
                    if (rg_self_loop_counter == rg_self_loop_repeat - 1) begin
                        rg_self_loop_active <= False;
                        ChannelMessage orig_cm = unpack(rg_self_loop_token);
                        if (orig_cm.body matches tagged Tag_Inner {.inner_data, .st, .*}
                            &&& inner_data matches tagged Tag_Ref {.r, .deallocate} &&& deallocate)
                            dec_rank = True;
                    end
                    rg_self_loop_counter <= rg_self_loop_counter + 1;
                end else if (is_for_ref_in && pmu.token_in.accept) begin 
                    ChannelMessage cm = unpack(input_fifos[i].first);
                    if (cm.body matches tagged Tag_Inner {.inner_data, .st, .*} &&& inner_data matches tagged Tag_Ref {.r, .deallocate} &&& deallocate) begin 
                        dec_rank = True;
                    end 
                    input_fifos[i].deq;
                end 
                
                if (has_ref_out && rg_self_loop_repeat > 0 && !rg_self_loop_active
                    && !channel_message_stream_end(unpack(pmu.token_out.dataout.Valid))) begin
                    pmu.token_out.ack;
                    ChannelMessage ref_cm = unpack(pmu.token_out.dataout.Valid);
                    ref_cm.id = fromMaybe(ref_cm.id, my_id);
                    rg_self_loop_token <= pack(ref_cm);
                    rg_self_loop_active <= True;
                    rg_self_loop_counter <= 0;
                    if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] SELF_LOOP: captured token_out, repeat=%0d", $time, x, y, rg_self_loop_repeat);
                // A trailing Tag_EndToken is not a ref: replaying it rg_self_loop_repeat
                // times would emit a burst of spurious stream ends. Pass it straight
                // through, exactly like the no-self-loop path below.
                end else if (has_ref_out) begin 
                    pmu.token_out.ack;
                    ChannelMessage ref_cm = unpack(pmu.token_out.dataout.Valid);
                    ref_cm.id = fromMaybe(ref_cm.id, my_id);
                    if (channel_message_inner_stream_end(ref_cm)) begin
                        rg_ref_end_token_acked[1] <= True;
                        if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] ET: rg_ref_end_token_acked set True (direct)", $time, x, y);
                    end
                    output_fifos[i].enq(pack(ref_cm));
                    if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] TOKEN_OUT: enqueued ref to output_fifos[%0d]", $time, x, y, i);
                end else if (has_tile_out) begin 
                    pmu.data_out.ack;
                    ChannelMessage tile_cm = unpack(pmu.data_out.dataout.Valid);
                    tile_cm.id = fromMaybe(tile_cm.id, my_id);
                    if (channel_message_inner_stream_end(tile_cm)) begin
                        rg_data_end_token_acked[1] <= True;
                        if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] ET: rg_data_end_token_acked set True", $time, x, y);
                    end
                    output_fifos[i].enq(pack(tile_cm));
                    if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] DATA_OUT: enqueued tile to output_fifos[%0d]", $time, x, y, i);
                end 

            end else if (input_fifos[i].notEmpty && output_fifos[i].notFull) begin 
                input_fifos[i].deq;
                output_fifos[i].enq(input_fifos[i].first);
            end
        end

        if (dec_rank) begin
            pw_rank_dec.send();
            // Chunk released: rearm the release-on-end-token one-shot for the next
            // stream through this unit.
            pw_release_counted_clr.send();
        end
    endrule

    // ================================================================
    // Configuration methods
    // ================================================================
    method Action set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) new_cfg);
        reconfiguring.send();

        Maybe#(StopToken) new_rank = tagged Invalid;
        Maybe#(UInt#(8)) new_evict_priority = tagged Invalid;
        Maybe#(StopToken) new_accum_rank = tagged Invalid;
        if (new_cfg matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Bufferize .buff: begin
                    if (`DEBUG_RMU != 0) $display("For sid: %d, pid: %d, storing rank_count to %d", fromMaybe(?, my_id).sid.id, fromMaybe(?, my_id).pid, rank_count_r);
                    rg_data_in_idx   <= buff.data_input_idx;
                    rg_token_in_idx  <= buff.token_input_idx;
                    rg_token_out_idx <= buff.token_output_idx;
                    rg_data_out_idx  <= buff.data_output_idx;
                    storage_limit    <= buff.storage_limit;
                    rank             <= buff.rank;
                    new_evict_priority = buff.evict_priority;
                    new_rank          = tagged Valid buff.rank;
                    new_accum_rank    = buff.accum_rank;
                    rg_accum_rank     <= buff.accum_rank;
                    if (buff.passthrough) begin
                        rg_self_loop_repeat <= 0;
                    end else if (buff.repeat_cfg.count > 1) begin
                        rg_self_loop_repeat <= 1;
                    end else begin
                        rg_self_loop_repeat <= buff.repeat_cfg.count;
                    end
                    rg_self_loop_active <= False;
                    rg_self_loop_promotes <= buff.repeat_cfg.promotes;

                    pw_rank_reset.send();
                    pw_release_counted_clr.send();
                    configured <= CONFIGURED;
                    rg_data_end_token_acked[0] <= False;
                    // A passthrough bufferize is a data-only self-draining FIFO: the
                    // PMU suppresses store-side token emit and the self-read drains
                    // solely through data_out, so no ref/token stream (and thus no ref
                    // end token) is ever produced. Pre-ack it here so the unit's done
                    // gate depends only on the data end token; otherwise done never
                    // asserts and the scheduler hangs waiting on this unit.
                    rg_ref_end_token_acked[0] <= buff.passthrough;
                end
            endcase
        end else begin
            configured <= NOT_SELECTED;
            pw_release_counted_clr.send();
            rg_data_end_token_acked[0] <= True;
            rg_ref_end_token_acked[0] <= True;
            rg_self_loop_repeat <= 0;
            rg_self_loop_active <= False;
        end

        UInt#(8) pmu_internal_repeat = 0;
        StopToken pmu_repeat_rank = 0;
        Bool pmu_repeat_promotes = False;
        Maybe#(ParallelConfig) pmu_parallel = tagged Invalid;
        Bool pmu_accum_reduces_t_st = False;
        Bool pmu_token_promotes_t_st = False;
        Bool pmu_passthrough = False;
        if (new_cfg matches tagged Valid .cfg2 &&& cfg2 matches tagged Tag_Bufferize .b2) begin
            pmu_passthrough = b2.passthrough;
            // In passthrough mode all transform features are forced off so the PMU
            // acts as a plain self-draining elastic FIFO (only end tokens matter).
            if (!b2.passthrough) begin
                if (b2.repeat_cfg.count > 1)
                    pmu_internal_repeat = b2.repeat_cfg.count;
                pmu_repeat_rank = b2.repeat_cfg.rank;
                pmu_repeat_promotes = b2.repeat_cfg.promotes;
                pmu_parallel = b2.parallel;
                pmu_accum_reduces_t_st = b2.accum_reduces_t_st_level;
                pmu_token_promotes_t_st = b2.token_promotes_t_st_level;
            end
        end
        pmu.reconfigure(new_rank, new_evict_priority, new_accum_rank, pmu_internal_repeat, pmu_repeat_rank, pmu_repeat_promotes, pmu_parallel, pmu_accum_reduces_t_st, pmu_token_promotes_t_st, pmu_passthrough);
    endmethod

    interface pmu_out_req_space = pmu.out_req_space;
    interface pmu_out_rsp_space = pmu.out_rsp_space;
    interface pmu_out_dealloc   = pmu.out_dealloc;
    interface pmu_out_upd       = pmu.out_upd;
    interface pmu_out_req_data  = pmu.out_req_data;

    interface pmu_in_req_space = pmu.in_req_space;
    interface pmu_in_rsp_space = pmu.in_rsp_space;
    interface pmu_in_dealloc   = pmu.in_dealloc;
    interface pmu_in_upd       = pmu.in_upd;
    interface pmu_in_req_data  = pmu.in_req_data;

    interface pmu_noc_out = pmu.noc_out;
    interface pmu_noc_in  = pmu.noc_in;

    method Bool all_outputs_end_token_dequeued();
        return rg_data_end_token_acked[1] && rg_ref_end_token_acked[1];
    endmethod

    method Action print_stats();
        pmu.print_stats();
    endmethod

    method Bool offchip_read_credit_wanted();
        return pmu.offchip_read_credit_wanted();
    endmethod
    method Bool offchip_write_credit_wanted();
        return pmu.offchip_write_credit_wanted();
    endmethod
    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod

endmodule

endpackage
