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
import SynthBSV_PMU::*;
import ConfigReg::*;

`include "DebugFlags.bsv"

typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

function UInt#(32) smallPoolSlots(BufferizeConfig b);
    Bool scalar_accum = b.rank == 1 && b.accum_rank == tagged Valid 2;
    UInt#(32) minimum = 4;
    if (!scalar_accum) begin
        // storage_limit counts references awaiting acceptance, not all live
        // sets. Preserve room for queued read data, retirement, and pending
        // writer/reference stages when replacing dynamic allocation by a pool.
        // All divisions below are elaboration-time constants, not a divider
        // on the configuration datapath.
        for (Integer n = 2; n <= valueOf(FRAMES_PER_SET); n = n + 1)
            if (b.size_hint == fromInteger(n))
                minimum = fromInteger(6 + (valueOf(FRAMES_PER_SET) + n - 1) / n);
    end
    return max(minimum, b.storage_limit);
endfunction

function Bool pooledAccum(BufferizeConfig b);
    // accum_rank 2 (scalar): the chunk close is the drain, so a chunk reduces
    // to one tile inside the pool itself.
    // accum_rank 3 (grouped): the chunk close ends only the fill pass, so the
    // pool supplies the fill's set and the ordinary accumulate RMW/drain rules
    // reduce it in place. Either way one chunk -- at most FRAMES_PER_SET tiles,
    // guaranteed by the size_hint bound -- occupies exactly one reserved set.
    //
    // accum_rank >= 4 spreads a single fill across several sets, which the
    // pool's one-chunk-one-set reservation cannot express, so deeper reduction
    // shapes stay on the general path.
    return b.rank == 1
           && (b.accum_rank == tagged Valid 2 || b.accum_rank == tagged Valid 3);
endfunction

function Bool useSmallPool(BufferizeConfig b);
    // External accumulation may retain arbitrarily many results before any
    // reads return. A fixed pool cannot preserve that behavior; internal loops
    // bound outstanding references and retire their results automatically.
    return b.size_hint >= 2 && b.size_hint <= fromInteger(valueOf(FRAMES_PER_SET)) && b.repeat_cfg.count > 0
                && (!isValid(b.accum_rank) || pooledAccum(b)) && !isValid(b.parallel)
                && !b.passthrough && b.rank > 0 && !isReleaseOnEndTokenRank(b.rank)
                && b.storage_limit <= fromInteger(valueOf(SETS))
                && valueOf(FRAMES_PER_SET) >= 2;
endfunction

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
    method Bool has_remote_output();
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

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) rg_pmu_config_pending <- mkReg(False);
    Reg#(Bool) rg_pmu_config_selected <- mkReg(False);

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
    PulseWire pw_rank_reset <- mkPulseWire;
    // Storage-limit credit refund, in units of rows-freed rather than a flat
    // 1-per-ref pulse. A non-parallel bufferize sends exactly one dealloc-ref
    // per stored row, so refunding 1 credit per arriving ref is exact. A
    // parallel (Blocked_To_Linear / Linear_To_Blocked) bufferize instead
    // batches an entire m-group's rows behind a small, fixed number of
    // control refs (one initial trigger + one per extra chunk_col sub-block
    // -- rg_par_chunks_per_mg total), so crediting 1 per ref badly
    // undercounts: 8 rows can be spent per m-group while only ~2 refs ever
    // arrive to refund it. Left uncorrected, credit drains by
    // (rows_per_mgroup_or_n - chunks_per_mg) every m-group and never
    // recovers, wedging admission of later matrices once the deficit
    // exceeds storage_limit (see GH #10 follow-up: a single matrix works,
    // but streaming a second one after it stalls partway through storing).
    // Fix: track how many of the expected chunks_per_mg refs have arrived
    // for the current m-group and, on the last one, refund the whole
    // m-group's row count (heads_per_mg) in one lump -- exactly matching
    // the rows actually consumed, independent of how few refs carried it.
    Wire#(Int#(32)) w_rank_dec_amt <- mkDWire(0);

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_rank_count;
        if (pw_rank_reset)
            rank_count_r <= 0;
        else
            rank_count_r <= rank_count_r + (pw_rank_inc ? 1 : 0) - w_rank_dec_amt;
    endrule
    Reg#(UInt#(32)) storage_limit <- mkConfigReg(0);
    // Passthrough is a cut-through FIFO: it never emits a ref/token, so no
    // dealloc ever comes back to refund a storage credit (see w_rank_dec_amt).
    // Admitting against storage_limit therefore wedges the unit for good after
    // exactly storage_limit chunk closes. Configs.bsv specifies the opposite --
    // passthrough spills instead of backpressuring its producer -- so the limit
    // simply does not gate admission here, the same way shuffle does not.
    // Tracked separately from storage_limit itself because rank_count_r is
    // signed: writing maxBound into the unsigned limit reads back as -1.
    Reg#(Bool) rg_pt_unbounded <- mkConfigReg(False);

    // Cut-through bypass arming (passthrough only).
    //
    // Measured: a passthrough stream that goes through the linked-list store path
    // sustains only ~0.66 tiles/cycle. The loss is a fixed 4-cycle bubble at every
    // 8-frame set crossing -- allocate, link, evict-list, reclaim, vp-free -- and in
    // cut-through none of it is hidden, because the reader is only a frame or two
    // behind the writer. A tile that never enters the list pays none of it.
    //
    // So while the PMU holds nothing and the output can accept, beats go straight
    // from the input port to the output port and the storage hierarchy is not
    // touched at all. The spill path remains exactly as before and takes over the
    // moment the output backpressures, which is the case it exists for.
    //
    // ORDERING: the bypass disarms permanently (for the current stream) as soon as
    // one beat has been handed to the PMU, and only re-arms on reconfiguration. A
    // bypassed beat could otherwise overtake beats still sitting in the spill list.
    // This is the conservative rule -- it gives up the fast path for the remainder
    // of a stream that backpressured once -- but it cannot reorder.
    Reg#(Bool) rg_pt_bypass_armed <- mkConfigReg(False);
    Reg#(Bool)    rg_par_credit_active     <- mkConfigReg(False);
    Reg#(UInt#(8)) rg_par_chunks_per_mg    <- mkConfigReg(1);
    Reg#(UInt#(8)) rg_par_heads_per_mg     <- mkConfigReg(1);
    Reg#(UInt#(8)) rg_par_credit_ref_ctr   <- mkConfigReg(0);
    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Bool) rg_shuffle <- mkConfigReg(False);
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
    // Output closure can precede the returned reference End in a routed loop.
    // Completion must also retire both inputs before the scheduler changes SID.
    Reg#(Bool) rg_data_input_ended[2] <- mkCReg(2, True);
    Reg#(Bool) rg_token_input_ended[2] <- mkCReg(2, True);

    Reg#(UInt#(8)) rg_self_loop_repeat <- mkReg(0);
    Array#(Reg#(UInt#(8))) rg_self_loop_counter <- mkCReg(2, 0);
    Array#(Reg#(Bool)) rg_self_loop_active <- mkCReg(2, False);
    Reg#(Bool) rg_self_loop_promotes <- mkReg(True);
    Array#(Reg#(ChannelMessageBits)) rg_self_loop_token <- mkCRegU(2);
    // In self-loop/repeat mode, the wrapper stands in for an external Ref
    // producer on token_in -- so once pmu.token_out delivers ITS OWN
    // standalone end token (there will never be another real Ref to
    // self-loop), the wrapper must also stand in for that producer's own
    // closing signal and synthesize a standalone end token onto
    // pmu.token_in. Nothing else ever will: token_in's real external port
    // input is never used at all while self-loop is active, so
    // BSV_PMU.bsv's own token_in-driven completion (phase8_end_token_forward,
    // which is what queues data_out's own trailing marker) can otherwise
    // never fire, and the unit never reports done. Set when that token_out
    // marker is observed; cleared once the synthesized message is accepted.
    Array#(Reg#(Bool)) rg_self_loop_end_pending <- mkCReg(2, False);

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    SynthBSV_PMU_IFC pmu <- mkSynthBSV_PMU(
        unpack(truncate(pack(x))), unpack(truncate(pack(y))), pack(neighbor_flags), stage_position);

    // Configuration crosses the synthesized core boundary atomically. Hold
    // every lane until it is applied, including lanes that would otherwise
    // pass through an unselected unit, so new-stream data cannot bypass setup.
    rule finish_pmu_config (rg_pmu_config_pending && !reconfiguring);
        pmu.configuration_applied();
        configured <= rg_pmu_config_selected ? CONFIGURED : NOT_SELECTED;
        rg_pmu_config_pending <= False;
    endrule

    rule drive_pmu_credit_grants;
        pmu.offchip_read_credit_grant(oc_rd_grant_w);
        pmu.offchip_write_credit_grant(oc_wr_grant_w);
    endrule

    function Bool isMyTile(ChannelMessage cm);
        if (cm.body matches tagged Tag_Data {.d, .st, .*}
            &&& isValid(my_id)
            &&& cm.id.sid == fromMaybe(?, my_id).sid
            &&& d matches tagged Tag_Tile .t)
            return True;
        else
            return False;
    endfunction

    function Bool isMyRef(ChannelMessage cm);
        if (cm.body matches tagged Tag_Data {.d, .st, .*}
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

    // Internal replay owns no physical token FIFO. The configured token
    // indices are ignored in this mode, so all lanes remain available to data
    // or unrelated traffic passing through this stage.
    function Bool isExternalTokenInput(ChannelMessage cm);
        return rg_self_loop_repeat == 0 && ((rg_shuffle ? isMyTile(cm) : isMyRef(cm)) || isMyEndToken(cm));
    endfunction

    // Read external FIFO contents independently of internal token presentation.
    // This avoids coupling token replay to FIFO forwarding/dequeue scheduling.
    Wire#(Maybe#(ChannelMessageBits)) w_external_token <- mkDWire(tagged Invalid);
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule present_external_token (configured == CONFIGURED
                                     && rg_self_loop_repeat == 0
                                     && fromInteger(i) == rg_token_in_idx
                                     && input_fifos[i].notEmpty);
            ChannelMessage cm = unpack(input_fifos[i].first);
            if (isExternalTokenInput(cm))
                w_external_token <= tagged Valid input_fifos[i].first;
        endrule
    end

    rule attach_token_input (!reconfiguring && configured == CONFIGURED
                             && (rg_self_loop_active[1] || rg_self_loop_end_pending[1]
                                 || isValid(w_external_token)));
        if (rg_self_loop_active[1]) begin
            ChannelMessage cm = unpack(rg_self_loop_token[1]);
            if (cm.body matches tagged Tag_Data {.inner_data, .st, .t_st}
                &&& inner_data matches tagged Tag_Ref {.addr, .old_dealloc}) begin
                Bool is_last = rg_self_loop_counter[1] == rg_self_loop_repeat - 1;
                Data new_data = tagged Tag_Ref tuple2(addr, is_last);
                StopToken new_st = is_last ? (rg_self_loop_promotes ? st + 1 : st) : 0;
                pmu.token_in.datain(pack(ChannelMessage {
                    body: tagged Tag_Data tuple3(new_data, new_st, t_st), id: cm.id
                }));
            end
        end else if (rg_self_loop_end_pending[1]) begin
            pmu.token_in.datain(pack(ChannelMessage {
                body: tagged Tag_EndToken, id: fromMaybe(?, my_id)
            }));
        end else if (w_external_token matches tagged Valid .bits) begin
            pmu.token_in.datain(bits);
        end
    endrule

    // Output-port space for the configured data output, and the resulting
    // bypass decision. attach_data_input and pt_bypass_forward below read the
    // SAME expression, so exactly one of the two paths claims a beat in a cycle.
    Bool pt_out_space = False;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        if (fromInteger(i) == rg_data_out_idx)
            pt_out_space = output_fifos[i].notFull;
    // The head of the data input must be a beat the bypass can actually carry.
    // Without this term pt_bypass_forward would fire every cycle while armed even
    // with nothing to move, and a rule that fires without doing work still blocks
    // the rules it conflicts with -- the same livelock shape as the passthrough
    // tail guard in BSV_PMU.bsv. It also keeps the suppression in
    // attach_data_input exact: presentation is withheld only when the bypass is
    // genuinely taking this beat, never leaving a beat claimed by neither path.
    Bool pt_in_ready = False;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        if (fromInteger(i) == rg_data_in_idx && input_fifos[i].notEmpty) begin
            ChannelMessage pt_head = unpack(input_fifos[i].first);
            pt_in_ready = isMyTile(pt_head) || isMyEndToken(pt_head);
        end
    Bool pt_bypass_now = configured == CONFIGURED && rg_pt_unbounded
                         && rg_pt_bypass_armed && pt_out_space && pt_in_ready;

    // Data presentation must not depend on same-cycle token output capture.
    rule attach_data_input if (!reconfiguring);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            Bool token_port = configured == CONFIGURED && rg_self_loop_repeat == 0
                && fromInteger(i) == rg_token_in_idx;
            Bool external_ref = token_port && input_fifos[i].notEmpty
                && isExternalTokenInput(unpack(input_fifos[i].first));
            Bool data_port = configured == CONFIGURED && fromInteger(i) == rg_data_in_idx;
            if (!external_ref && data_port && !pt_bypass_now && input_fifos[i].notEmpty) begin
                ChannelMessage cm = unpack(input_fifos[i].first);
                if (isMyEndToken(cm)
                    || (isMyTile(cm) && (rg_shuffle || rg_pt_unbounded
                                        || rank_count_r <= unpack(zeroExtend(pack(storage_limit))))))
                    pmu.data_in.datain(input_fifos[i].first);
            end
        end
    endrule 

    // Cut-through: input port -> output port, never touching the PMU. Only
    // reachable while armed, which means the PMU is holding nothing for this
    // stream, so nothing can be overtaken. Mutually exclusive with
    // dequeue_and_pass's tile-output arm by construction: an empty PMU has no
    // data_out to forward.
    rule pt_bypass_forward (!reconfiguring && pt_bypass_now);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (fromInteger(i) == rg_data_in_idx && input_fifos[i].notEmpty) begin
                ChannelMessage cm = unpack(input_fifos[i].first);
                if (isMyTile(cm) || isMyEndToken(cm)) begin
                    input_fifos[i].deq;
                    ChannelMessage out_cm = cm;
                    out_cm.id = fromMaybe(out_cm.id, my_id);
                    for (Integer o = 0; o < valueOf(NUM_PORTS); o = o + 1)
                        if (fromInteger(o) == rg_data_out_idx)
                            output_fifos[o].enq(pack(out_cm));
                    // The PMU never sees this stream, so it will never emit the
                    // trailing end token the done gate waits on. Ack it here.
                    //
                    // rg_data_input_ended likewise: the done gate requires it, but
                    // it is otherwise only set by dequeue_data_tile, which a
                    // bypassed beat never reaches. Without this a fully bypassed
                    // stream completes on the wire and then hangs the group
                    // scheduler forever, because the unit never reports done.
                    if (channel_message_inner_stream_end(out_cm)) begin
                        rg_data_end_token_acked[1] <= True;
                        rg_data_input_ended[1] <= True;
                    end
                    if (`DEBUG_RMU != 0)
                        $display("[%0t] RMU[%0d,%0d] PT_BYPASS: forwarded %0d -> %0d (end=%0d)",
                                 $time, x, y, i, rg_data_out_idx,
                                 pack(channel_message_inner_stream_end(out_cm)));
                end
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
                if (is_et) rg_data_input_ended[1] <= True;
                Bool boundary = False;
                StopToken cm_st = 0;
                if (cm.body matches tagged Tag_Data {.inner_data, .st, .*}) begin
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
                if (boundary && !rg_shuffle) begin
                    Bool is_accum_fill = False;
                    if (rg_accum_rank matches tagged Valid .ar &&& cm_st <= ar)
                        is_accum_fill = True;
                    if (!is_accum_fill)
                        pw_rank_inc.send();
                end
                // One beat in the spill path is enough to forbid the bypass for
                // the rest of the stream: see rg_pt_bypass_armed.
                if (rg_pt_unbounded) rg_pt_bypass_armed <= False;
                input_fifos[i].deq;
            end
        end
    endrule

    PulseWire pw_ref_consumed <- mkPulseWire;

    // A PMU token acceptance must retire its source FIFO in the same cycle.
    // Output forwarding can be blocked by accumulator/end-token rules even
    // when token_in accepts. Coupling the dequeue to that forwarding rule let
    // the PMU accept a reference again on the next cycle (GH #18 accum_chunk).
    (* conflict_free = "dequeue_data_tile, dequeue_external_token" *)
    rule dequeue_external_token (!reconfiguring && configured == CONFIGURED
                                 && rg_self_loop_repeat == 0
                                 && !rg_self_loop_active[1] && !rg_self_loop_end_pending[1]
                                 && pmu.token_in.accept);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (fromInteger(i) == rg_token_in_idx && input_fifos[i].notEmpty
                && isExternalTokenInput(unpack(input_fifos[i].first))) begin
                ChannelMessage cm = unpack(input_fifos[i].first);
                if (isMyEndToken(cm)) rg_token_input_ended[1] <= True;
                if (cm.body matches tagged Tag_Data {.inner_data, .st, .*}
                    &&& inner_data matches tagged Tag_Ref {.r, .deallocate} &&& deallocate)
                    pw_ref_consumed.send();
                input_fifos[i].deq;
            end
        end
    endrule

    // Retire an accepted internal token even when unrelated output forwarding
    // is blocked (notably while the data-side end token is consumed).
    rule retire_self_loop_token (!reconfiguring && configured == CONFIGURED
                                 && (rg_self_loop_active[1] || rg_self_loop_end_pending[1])
                                 && pmu.token_in.accept);
        if (rg_self_loop_active[1]) begin
            if (rg_self_loop_counter[1] == rg_self_loop_repeat - 1) begin
                rg_self_loop_active[1] <= False;
                ChannelMessage orig_cm = unpack(rg_self_loop_token[1]);
                if (orig_cm.body matches tagged Tag_Data {.inner_data, .st, .*}
                    &&& inner_data matches tagged Tag_Ref {.r, .deallocate} &&& deallocate)
                    pw_ref_consumed.send();
            end
            rg_self_loop_counter[1] <= rg_self_loop_counter[1] + 1;
        end else begin
            rg_self_loop_end_pending[1] <= False;
            rg_token_input_ended[1] <= True;
        end
    endrule

    // Classify token inputs before either consumer rule runs. Reading the
    // token FIFO's first method inside dequeue_and_pass conflicts with the
    // external-token dequeue on production CReg FIFOs, even when no forwarding
    // occurs. Passing only this classification keeps their actual accesses disjoint.
    Vector#(NUM_PORTS, Wire#(Bool)) w_external_ref <- replicateM(mkDWire(False));
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule classify_external_ref (configured == CONFIGURED
                                    && rg_self_loop_repeat == 0
                                    && fromInteger(i) == rg_token_in_idx
                                    && input_fifos[i].notEmpty);
            ChannelMessage cm = unpack(input_fifos[i].first);
            w_external_ref[i] <= isExternalTokenInput(cm);
        endrule
    end

    // Internal capture does not access forwarding FIFOs. The shared token ack
    // is called by forwarding only when self-loop is disabled.
    rule capture_self_loop_token (!reconfiguring && configured == CONFIGURED
                                  && rg_self_loop_repeat > 0
                                  && !rg_self_loop_active[0] && !rg_self_loop_end_pending[0]
                                  && isValid(pmu.token_out.dataout));
                    pmu.token_out.ack;
                    ChannelMessage ref_cm = unpack(pmu.token_out.dataout.Valid);
                    ref_cm.id = fromMaybe(ref_cm.id, my_id);
                    if (channel_message_inner_stream_end(ref_cm)) begin
                        // pmu.token_out's own conduit has now closed for
                        // good. There is no Ref here to self-loop -- capturing
                        // it would deadlock the self-loop forever, since
                        // attach_inputs's replay only matches a captured
                        // Tag_Ref, so a captured Tag_EndToken is silently
                        // never replayed and rg_self_loop_active never clears
                        // again -- but it also must NOT be forwarded to
                        // output_fifos[i] the way the rg_self_loop_repeat==0
                        // case below does: self-loop/repeat mode never
                        // exposes the token_in/token_out conduit externally
                        // at all (that round-trip elimination is the entire
                        // point of the mode), so nothing external is waiting
                        // on this port and a lone marker landing there with
                        // no preceding traffic would be a protocol violation
                        // for whatever (if anything) is wired to it. Consumed
                        // internally instead.
                        rg_ref_end_token_acked[1] <= True;
                        // Self-loop/repeat mode substitutes for the external
                        // Ref producer on token_in, so it must also
                        // substitute for that producer's own closing signal
                        // -- see rg_self_loop_end_pending's doc.
                        rg_self_loop_end_pending[0] <= True;
                        if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] ET: rg_ref_end_token_acked set True (self-loop), synthesizing token_in end", $time, x, y);
                    end else begin
                        rg_self_loop_token[0] <= pack(ref_cm);
                        rg_self_loop_active[0] <= True;
                        rg_self_loop_counter[0] <= 0;
                        if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] SELF_LOOP: captured token_out, repeat=%0d", $time, x, y, rg_self_loop_repeat);
                    end
    endrule

    function Bool dequeueAndPassHasWork();
        Bool has_work = False;
        Bool can_forward_ref = rg_self_loop_repeat == 0;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            Bool is_data_in_port = configured == CONFIGURED && fromInteger(i) == rg_data_in_idx;
            Bool is_ref_input = w_external_ref[i];
            Bool has_ref_output = can_forward_ref && fromInteger(i) == rg_token_out_idx
                && output_fifos[i].notFull && isValid(pmu.token_out.dataout);
            Bool has_tile_output = fromInteger(i) == rg_data_out_idx
                && output_fifos[i].notFull && isValid(pmu.data_out.dataout);
            Bool has_passthrough = !is_data_in_port && !is_ref_input
                && !has_ref_output && !has_tile_output
                && input_fifos[i].notEmpty && output_fifos[i].notFull;
            // Match actions in dequeue_and_pass, not merely pending inputs.
            has_work = has_work || (has_ref_output && can_forward_ref)
                || has_tile_output || has_passthrough;
        end
        return has_work;
    endfunction

    (* conflict_free = "capture_self_loop_token, dequeue_and_pass" *)
    (* conflict_free = "dequeue_data_tile, dequeue_and_pass" *)
    (* conflict_free = "dequeue_external_token, dequeue_and_pass" *)
    rule dequeue_and_pass if (!reconfiguring && !rg_pmu_config_pending && dequeueAndPassHasWork());

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            Bool is_for_ref_in = w_external_ref[i];
            Bool is_data_in_port = configured == CONFIGURED && (fromInteger(i) == rg_data_in_idx);

            let has_ref_out = (rg_self_loop_repeat == 0 &&& fromInteger(i) == rg_token_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.token_out.dataout));
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.data_out.dataout));

            if (is_for_ref_in || has_ref_out || has_tile_out) begin

                if (has_ref_out && rg_self_loop_repeat == 0) begin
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

            end else if (!is_data_in_port && input_fifos[i].notEmpty && output_fifos[i].notFull) begin
                input_fifos[i].deq;
                output_fifos[i].enq(input_fifos[i].first);
            end
        end

    endrule

    rule refund_consumed_ref (pw_ref_consumed);
        if (rg_par_credit_active) begin
            // Lump-refund once every chunks_per_mg refs (see the
            // rg_par_credit_* comment above canon_rank_count): earlier
            // refs in the m-group refund nothing on their own, but
            // nothing is lost -- the whole m-group's rows land in one
            // shot on the last expected ref, well before the next
            // matrix's store would otherwise stall on stale credit.
            UInt#(8) next_ctr = rg_par_credit_ref_ctr + 1;
            if (next_ctr >= rg_par_chunks_per_mg) begin
                rg_par_credit_ref_ctr <= 0;
                w_rank_dec_amt <= unpack(zeroExtend(pack(rg_par_heads_per_mg)));
            end else begin
                rg_par_credit_ref_ctr <= next_ctr;
            end
        end else begin
            w_rank_dec_amt <= 1;
        end
        // Chunk released: rearm the release-on-end-token one-shot for the next
        // stream through this unit.
        pw_release_counted_clr.send();
    endrule

    // ================================================================
    // Configuration methods
    // ================================================================
    method Action set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) new_cfg) if (!rg_pmu_config_pending);
        reconfiguring.send();
        configured <= SELECTED_BUT_NOT_CONFIGURED;
        rg_pmu_config_pending <= True;
        rg_pmu_config_selected <= isValid(new_cfg);

        Maybe#(StopToken) new_rank = tagged Invalid;
        Maybe#(UInt#(8)) new_evict_priority = tagged Invalid;
        Maybe#(StopToken) new_accum_rank = tagged Invalid;
        Bool shuffle_enabled = False;
        Maybe#(Tuple3#(StopToken, UInt#(8), ShuffleOffset)) shuffle_setup = tagged Invalid;
        if (new_cfg matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Shuffle .sh: begin
                    if (sh.data_input_idx == sh.index_input_idx)
                        $fatal(1, "shuffle data and index inputs must use distinct ports");
                    shuffle_enabled = True;
                    shuffle_setup = tagged Valid tuple3(sh.logical_rank, sh.num_buckets, sh.index_offset);
                    rg_data_in_idx <= sh.data_input_idx;
                    rg_token_in_idx <= sh.index_input_idx;
                    rg_data_out_idx <= sh.data_output_idx;
                    rg_token_out_idx <= sh.index_output_idx;
                    if (sh.data_output_idx == sh.index_output_idx)
                        $fatal(1, "shuffle data and index outputs must use distinct ports");
                    storage_limit <= maxBound;
                    rg_pt_unbounded <= False;
                    rg_pt_bypass_armed <= False;
                    rank <= sh.rank;
                    new_rank = tagged Valid sh.rank;
                    new_evict_priority = sh.evict_priority;
                    rg_accum_rank <= tagged Invalid;
                    rg_self_loop_repeat <= 0;
                    rg_self_loop_active[1] <= False;
                    rg_self_loop_end_pending[1] <= False;
                    rg_par_credit_active <= False;
                    rg_par_credit_ref_ctr <= 0;
                    pw_rank_reset.send();
                    pw_release_counted_clr.send();
                    rg_data_end_token_acked[0] <= False;
                    rg_ref_end_token_acked[0] <= False;
                    rg_data_input_ended[0] <= False;
                    rg_token_input_ended[0] <= False;
                end
                tagged Tag_Bufferize .buff: begin
                    if (`DEBUG_RMU != 0) $display("For sid: %d, pid: %d, storing rank_count to %d", fromMaybe(?, my_id).sid.id, fromMaybe(?, my_id).pid, rank_count_r);
                    rg_data_in_idx   <= buff.data_input_idx;
                    rg_token_in_idx  <= buff.token_input_idx;
                    rg_token_out_idx <= buff.token_output_idx;
                    rg_data_out_idx  <= buff.data_output_idx;
                    storage_limit    <= useSmallPool(buff) ? smallPoolSlots(buff) : buff.storage_limit;
                    rg_pt_unbounded  <= buff.passthrough;
                    rg_pt_bypass_armed <= buff.passthrough;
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
                    rg_self_loop_active[1] <= False;
                    rg_self_loop_end_pending[1] <= False;
                    rg_self_loop_promotes <= buff.repeat_cfg.promotes;

                    if (buff.parallel matches tagged Valid .pc) begin
                        // Mirrors BSV_PMU.bsv's own n_chunks/heads_per_mg split
                        // (phase8_accept_token et al.): Blocked_To_Linear reads
                        // rows_per_mgroup chunk_col sub-blocks of n heads each;
                        // Linear_To_Blocked reads n sub-blocks of rows_per_mgroup
                        // heads each. Either way, chunks_per_mg refs arrive per
                        // m-group and heads_per_mg rows were actually stored for
                        // it -- that's the amount to refund once every
                        // chunks_per_mg refs.
                        Bool l2b = (pc.mode == Linear_To_Blocked);
                        rg_par_chunks_per_mg <= l2b ? pc.n : pc.rows_per_mgroup;
                        rg_par_heads_per_mg  <= l2b ? pc.rows_per_mgroup : pc.n;
                        rg_par_credit_active <= True;
                    end else begin
                        rg_par_credit_active <= False;
                    end
                    rg_par_credit_ref_ctr <= 0;

                    pw_rank_reset.send();
                    pw_release_counted_clr.send();
                    rg_data_end_token_acked[0] <= False;
                    // A passthrough bufferize is a data-only self-draining FIFO: the
                    // PMU suppresses store-side token emit and the self-read drains
                    // solely through data_out, so no ref/token stream (and thus no ref
                    // end token) is ever produced. Pre-ack it here so the unit's done
                    // gate depends only on the data end token; otherwise done never
                    // asserts and the scheduler hangs waiting on this unit.
                    rg_ref_end_token_acked[0] <= buff.passthrough;
                    rg_data_input_ended[0] <= False;
                    rg_token_input_ended[0] <= buff.passthrough;
                end
            endcase
        end else begin
            rg_pt_unbounded <= False;
            rg_pt_bypass_armed <= False;
            pw_release_counted_clr.send();
            rg_data_end_token_acked[0] <= True;
            rg_ref_end_token_acked[0] <= True;
            rg_data_input_ended[0] <= True;
            rg_token_input_ended[0] <= True;
            rg_self_loop_repeat <= 0;
            rg_self_loop_active[1] <= False;
            rg_self_loop_end_pending[1] <= False;
            rg_par_credit_active <= False;
            rg_par_credit_ref_ctr <= 0;
        end

        Bool small_pool = False;
        UInt#(8) small_repeats = 1;
        UInt#(16) small_length = 2;
        UInt#(32) small_slots = 0;
        UInt#(8) pmu_internal_repeat = 0;
        StopToken pmu_repeat_rank = 0;
        Bool pmu_repeat_promotes = False;
        Maybe#(ParallelConfig) pmu_parallel = tagged Invalid;
        Bool pmu_accum_reduces_t_st = False;
        Bool pmu_token_promotes_t_st = False;
        Bool pmu_passthrough = False;
        if (new_cfg matches tagged Valid .cfg2 &&& cfg2 matches tagged Tag_Bufferize .b2) begin
            pmu_passthrough = b2.passthrough;
            small_pool = useSmallPool(b2);
            small_length = b2.size_hint;
            small_repeats = max(1, b2.repeat_cfg.count);
            small_slots = smallPoolSlots(b2);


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
        rg_shuffle <= shuffle_enabled;
        pmu.configure(SynthPMUConfig {
            new_rank: new_rank,
            new_evict_priority: new_evict_priority,
            new_accum_rank: new_accum_rank,
            internal_repeat: pmu_internal_repeat,
            repeat_rank_in: pmu_repeat_rank,
            repeat_promotes_in: pmu_repeat_promotes,
            parallel_cfg: pmu_parallel,
            accum_reduces_t_st_level: pmu_accum_reduces_t_st,
            token_promotes_t_st_level: pmu_token_promotes_t_st,
            passthrough_in: pmu_passthrough,
            small_enabled: small_pool,
            small_slots: small_slots,
            small_repeats: small_repeats,
            small_length: small_length,
            shuffle_setup: shuffle_setup
        });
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
        return !rg_pmu_config_pending && pmu.streams_empty()
            && rg_data_end_token_acked[1] && rg_ref_end_token_acked[1]
            && rg_data_input_ended[1] && rg_token_input_ended[1];
    endmethod

    method Action print_stats();
        pmu.print_stats();
    endmethod

    method Bool has_remote_output() = pmu.has_remote_output();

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
