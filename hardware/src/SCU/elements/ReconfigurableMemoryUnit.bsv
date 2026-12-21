`ifdef RTL_FREEZE
package ReconfigurableMemoryUnit;

import Vector::*;
import GetPut::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
`ifdef RTL_FREEZE
import FreezeAXI::*;
`endif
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
        // Short streams use a bounded pipeline allowance above storage_limit.
        // Preserve room for queued read data, retirement, and pending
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
                && b.storage_limit > 0 && b.storage_limit <= fromInteger(valueOf(SETS))
                && valueOf(FRAMES_PER_SET) >= 2;
endfunction

interface MemoryUnit;
`ifdef RTL_FREEZE
    interface Vector#(4, FreezeAXIMaster) memory_masters;
    method Bool memory_pending();
    method Bool memory_error();
`endif
    method Action set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
    // True from set_new_config until the synthesized PMU has applied it. Every
    // lane is held meanwhile; fixtures that time their inputs wait on this.
    (* always_ready *)
    method Bool configuration_pending();
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) pmu_out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) pmu_out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  pmu_out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      pmu_out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits))      pmu_out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  pmu_out_req_data;

    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) pmu_in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) pmu_in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  pmu_in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      pmu_in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits))      pmu_in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  pmu_in_req_data;

    interface Get#(PMUNocBits) pmu_noc_out;
    interface Put#(PMUNocBits) pmu_noc_in;

    method Action print_stats();
    method Bool has_remote_output();
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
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
    Vector#(NUM_DIRS, Bool) neighbor_flags
) (MemoryUnit);

`ifdef RTL_FREEZE
    Reg#(Bool) rg_internal_error <- mkReg(False);
    Vector#(5,PulseWire) pw_internal_errors <- replicateM(mkPulseWireOR);
    Bool internal_error_now = False;
    for (Integer fault = 0; fault < valueOf(5); fault = fault + 1)
        internal_error_now = internal_error_now || pw_internal_errors[fault];
    rule latch_internal_error(internal_error_now);
        rg_internal_error <= True;
    endrule
`endif
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) rg_pmu_config_pending <- mkReg(False);
    Reg#(Bool) rg_pmu_config_selected <- mkReg(False);

    Reg#(UInt#(TLog#(NUM_PORTS))) rg_data_in_idx   <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_token_in_idx  <- mkReg(1);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_token_out_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_data_out_idx  <- mkReg(1);

    PulseWire reconfiguring <- mkPulseWire;
    // storage_limit accounting and admission live in mkSynthBSV_PMU, where the
    // PMU's final-read refund is visible in the cycle it happens; this unit
    // derives the per-configuration parameters (SynthPMUCapacityConfig).
    Reg#(Bool) rg_passthrough_mode <- mkConfigReg(False);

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
    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Bool) rg_shuffle <- mkConfigReg(False);
    Reg#(Maybe#(StopToken)) rg_accum_rank <- mkReg(tagged Invalid);
    Reg#(Bool) rg_data_end_token_acked[2] <- mkCReg(2, True);
    Reg#(Bool) rg_ref_end_token_acked[2] <- mkCReg(2, True);
    // Output closure can precede the returned reference End in a routed loop.
    // Completion must also retire both inputs before the scheduler changes SID.
    Reg#(Bool) rg_data_input_ended[2] <- mkCReg(2, True);
    Reg#(Bool) rg_token_input_ended[2] <- mkCReg(2, True);

    Reg#(UInt#(16)) rg_self_loop_repeat <- mkReg(0);
    Array#(Reg#(UInt#(16))) rg_self_loop_counter <- mkCReg(2, 0);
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

    // Internal replay and self-draining passthrough own no external token
    // FIFO. Ignoring token indices in these modes also keeps an aliased data
    // End from being consumed by both the data and external-token rules.
    function Bool isExternalTokenInput(ChannelMessage cm);
        return !rg_passthrough_mode && rg_self_loop_repeat == 0 && ((rg_shuffle ? isMyTile(cm) : isMyRef(cm)) || isMyEndToken(cm));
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

    // Observe pipeline FIFO heads before either consumer runs. A forwarding
    // guard that reads the selected data FIFO directly conflicts with its
    // same-cycle dequeue on production CReg FIFOs, even when bypass is disabled.
    // These wires preserve the pre-dequeue head without adding a clock of delay.
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessageBits))) w_input_head <- replicateM(mkDWire(tagged Invalid));
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule classify_input_head (!reconfiguring && input_fifos[i].notEmpty);
            w_input_head[i] <= tagged Valid input_fifos[i].first;
        endrule
    end

    // Output-port space for the configured data output, and the resulting
    // bypass decision. attach_data_input and dequeue_and_pass below read the
    // SAME expression, so exactly one of the two paths claims a beat in a cycle.
    Bool pt_out_space = False;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        if (fromInteger(i) == rg_data_out_idx)
            pt_out_space = output_fifos[i].notFull;
    // The head of the data input must be a beat the bypass can actually carry.
    // Without this term the cut-through arm would be eligible while armed even
    // with nothing to move, and a rule that fires without doing work still blocks
    // the rules it conflicts with -- the same livelock shape as the passthrough
    // tail guard in BSV_PMU.bsv. It also keeps the suppression in
    // attach_data_input exact: presentation is withheld only when the bypass is
    // genuinely taking this beat, never leaving a beat claimed by neither path.
    Bool pt_in_ready = False;
    ChannelMessage pt_message = unpack(0);
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        if (fromInteger(i) == rg_data_in_idx && isValid(w_input_head[i])) begin
            ChannelMessage pt_head = unpack(fromMaybe(0, w_input_head[i]));
            pt_message = pt_head;
            pt_in_ready = isMyTile(pt_head) || isMyEndToken(pt_head);
        end
    Bool pt_bypass_now = configured == CONFIGURED && rg_passthrough_mode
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
                // The PMU core applies storage_limit admission to tiles.
                if (isMyEndToken(cm) || isMyTile(cm))
                    pmu.data_in.datain(input_fifos[i].first);
            end
        end
    endrule

    // ================================================================
    // Dequeue data tile: separated from dequeue_and_pass so that
    // token-in / data-out / token-out implicit guards cannot block
    // the data FIFO dequeue.
    // ================================================================
    rule dequeue_data_tile if (!reconfiguring && configured == CONFIGURED && pmu.data_in.accept);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (fromInteger(i) == rg_data_in_idx
                && input_fifos[i].notEmpty
                && (isMyTile(unpack(input_fifos[i].first))
                    || isMyEndToken(unpack(input_fifos[i].first)))) begin
                ChannelMessage cm = unpack(input_fifos[i].first);
                if (isMyEndToken(cm)) rg_data_input_ended[1] <= True;
                // One beat in the spill path is enough to forbid the bypass for
                // the rest of the stream: see rg_pt_bypass_armed.
                if (rg_passthrough_mode) rg_pt_bypass_armed <= False;
                input_fifos[i].deq;
            end
        end
    endrule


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
                && isValid(w_input_head[i]) && output_fifos[i].notFull;
            // Match actions in dequeue_and_pass, not merely pending inputs.
            has_work = has_work || (has_ref_output && can_forward_ref)
                || has_tile_output || has_passthrough;
        end
        return has_work;
    endfunction

    (* conflict_free = "capture_self_loop_token, dequeue_and_pass" *)
    (* conflict_free = "dequeue_data_tile, dequeue_and_pass" *)
    (* conflict_free = "dequeue_external_token, dequeue_and_pass" *)
    // Cut-through and ordinary forwarding share one rule. Separate rules with
    // dynamic port selectors conflict on every pipeline FIFO, even when their
    // configured ports differ, starving unrelated lanes under continuous input.
    rule dequeue_and_pass if (!reconfiguring && !rg_pmu_config_pending
                             && (pt_bypass_now || dequeueAndPassHasWork()));

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            Bool is_for_ref_in = w_external_ref[i];
            Bool is_data_in_port = configured == CONFIGURED && (fromInteger(i) == rg_data_in_idx);

            let has_ref_out = (rg_self_loop_repeat == 0 &&& fromInteger(i) == rg_token_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.token_out.dataout));
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.data_out.dataout));

            Bool bypass_input = pt_bypass_now && is_data_in_port;
            Bool bypass_output = pt_bypass_now && fromInteger(i) == rg_data_out_idx;
            if (bypass_input) input_fifos[i].deq;

            // Reserve only the selected output for cut-through. If input and
            // output indices differ, an ordinary message on that output's input
            // waits; all other ports remain eligible in this same cycle.
            if (bypass_output) begin
                ChannelMessage out_cm = pt_message;
                out_cm.id = fromMaybe(out_cm.id, my_id);
                output_fifos[i].enq(pack(out_cm));
                // A fully bypassed stream never reaches PMU end accounting.
                if (channel_message_inner_stream_end(out_cm)) begin
                    rg_data_end_token_acked[1] <= True;
                    rg_data_input_ended[1] <= True;
                end
                if (`DEBUG_RMU != 0)
                    $display("[%0t] RMU[%0d,%0d] PT_BYPASS: forwarded %0d -> %0d (end=%0d)",
                             $time, x, y, rg_data_in_idx, i,
                             pack(channel_message_inner_stream_end(out_cm)));
            end else if (is_for_ref_in || has_ref_out || has_tile_out) begin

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

            end else if (!is_data_in_port && isValid(w_input_head[i]) && output_fifos[i].notFull) begin
                input_fifos[i].deq;
                output_fifos[i].enq(fromMaybe(0, w_input_head[i]));
            end
        end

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
        // Shuffle and unselected units neither reserve nor refund.
        SynthPMUCapacityConfig capacity = SynthPMUCapacityConfig {
            limit: maxBound, unit: 1, tiles: False, rank: 0, accum: False,
            exempt: True, refunds: False, pool: False };
        if (new_cfg matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Shuffle .sh: begin
                    if (sh.data_input_idx == sh.index_input_idx)

`ifdef RTL_FREEZE
                        pw_internal_errors[0].send();
`else
                        $fatal(1, "shuffle data and index inputs must use distinct ports");
`endif

                    shuffle_enabled = True;
                    shuffle_setup = tagged Valid tuple3(sh.logical_rank, sh.num_buckets, sh.index_offset);
                    rg_data_in_idx <= sh.data_input_idx;
                    rg_token_in_idx <= sh.index_input_idx;
                    rg_data_out_idx <= sh.data_output_idx;
                    rg_token_out_idx <= sh.index_output_idx;
                    if (sh.data_output_idx == sh.index_output_idx)

`ifdef RTL_FREEZE
                        pw_internal_errors[1].send();
`else
                        $fatal(1, "shuffle data and index outputs must use distinct ports");
`endif

                    rg_passthrough_mode <= False;
                    rg_pt_bypass_armed <= False;
                    rank <= sh.rank;
                    new_rank = tagged Valid sh.rank;
                    new_evict_priority = sh.evict_priority;
                    rg_accum_rank <= tagged Invalid;
                    rg_self_loop_repeat <= 0;
                    rg_self_loop_active[1] <= False;
                    rg_self_loop_end_pending[1] <= False;
                    rg_data_end_token_acked[0] <= False;
                    rg_ref_end_token_acked[0] <= False;
                    rg_data_input_ended[0] <= False;
                    rg_token_input_ended[0] <= False;
                end
                tagged Tag_Bufferize .buff: begin
                    rg_data_in_idx   <= buff.data_input_idx;
                    rg_token_in_idx  <= buff.token_input_idx;
                    rg_token_out_idx <= buff.token_output_idx;
                    rg_data_out_idx  <= buff.data_output_idx;
                    if (!buff.passthrough && buff.storage_limit == 0)

`ifdef RTL_FREEZE
                        pw_internal_errors[2].send();
`else
                        $fatal(1, "Bufferize storage_limit must be positive");
`endif

                    if (!buff.passthrough && !isValid(buff.accum_rank)
                        &&& buff.parallel matches tagged Valid .pc) begin
                        UInt#(32) heads = zeroExtend(pc.mode == Linear_To_Blocked
                                                    ? pc.rows_per_mgroup : pc.n);
                        StopToken matrix_rank = pc.mode == Linear_To_Blocked ? 4 : 2;
                        UInt#(32) minimum = (buff.repeat_cfg.count > 1
                                            && buff.repeat_cfg.rank >= matrix_rank)
                                            ? heads * zeroExtend(pc.m) : heads;
                        if (buff.storage_limit < minimum)

`ifdef RTL_FREEZE
                        pw_internal_errors[3].send();
`else
                        $fatal(1, "Bufferize storage_limit=%0d below parallel atomic-group minimum=%0d",
                                   buff.storage_limit, minimum);
`endif

                    end
                    StopToken cr = buff.rank;
                    if (!buff.passthrough) begin
                        if (buff.parallel matches tagged Valid .pc)
                            cr = pc.mode == Linear_To_Blocked ? 1 : 2;
                        if (buff.accum_rank matches tagged Valid .ar)
                            cr = isValid(buff.parallel) ? ar : (ar >= 2 ? ar - 1 : 1);
                    end
                    // Retile units have a fixed length from ParallelConfig, so
                    // their capacity is counted in tiles: a unit starts only if
                    // a whole unit fits, then each stored tile reserves one and
                    // each final-pass read returns one.
                    Bool tile_capacity = False;
                    UInt#(32) unit = 1;
                    UInt#(32) unit_count = buff.storage_limit;
                    if (!buff.passthrough && !isValid(buff.accum_rank)
                        &&& buff.parallel matches tagged Valid .pc) begin
                        tile_capacity = True;
                        unit = zeroExtend(pc.cols_per_chunk)
                            * zeroExtend(pc.mode == Linear_To_Blocked ? pc.n : pc.rows_per_mgroup);
                        if (unit == 0)

`ifdef RTL_FREEZE
                        pw_internal_errors[4].send();
`else
                        $fatal(1, "Bufferize parallel unit must hold at least one tile");
`endif

                        // One unit beyond the atomic group fully overlaps store
                        // and read. More only races stores against the reads.
                        UInt#(32) heads = zeroExtend(pc.mode == Linear_To_Blocked
                                                     ? pc.rows_per_mgroup : pc.n);
                        StopToken matrix_rank = pc.mode == Linear_To_Blocked ? 4 : 2;
                        UInt#(32) atomic = (buff.repeat_cfg.count > 1
                                            && buff.repeat_cfg.rank >= matrix_rank)
                                           ? heads * zeroExtend(pc.m) : heads;
                        unit_count = min(buff.storage_limit, atomic + 1);
                    end
                    // Passthrough ignores storage_limit and holds no reservation:
                    // it spills rather than backpressuring its producer
                    // (credit-less cross-chip use). External-loop accumulation
                    // also ignores it: its consumer may retain arbitrarily many
                    // results before returning any reference.
                    Bool external_accum = !buff.passthrough && isValid(buff.accum_rank)
                        && buff.repeat_cfg.count == 0;
                    UInt#(64) unit_limit = zeroExtend(unit_count) * zeroExtend(unit);
                    capacity = SynthPMUCapacityConfig {
                        limit: useSmallPool(buff) ? smallPoolSlots(buff)
                            : (unit_limit > zeroExtend(UInt#(32)'(maxBound)) ? maxBound : truncate(unit_limit)),
                        unit: unit,
                        tiles: tile_capacity,
                        rank: cr,
                        accum: !buff.passthrough && isValid(buff.accum_rank),
                        exempt: buff.passthrough || external_accum,
                        refunds: !external_accum,
                        pool: useSmallPool(buff) };
                    rg_passthrough_mode  <= buff.passthrough;
                    rg_pt_bypass_armed <= buff.passthrough;
                    rank             <= buff.rank;
                    new_evict_priority = buff.evict_priority;
                    new_rank          = tagged Valid buff.rank;
                    new_accum_rank    = buff.accum_rank;
                    rg_accum_rank     <= buff.passthrough ? tagged Invalid : buff.accum_rank;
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
            rg_passthrough_mode <= False;
            rg_pt_bypass_armed <= False;
            rg_data_end_token_acked[0] <= True;
            rg_ref_end_token_acked[0] <= True;
            rg_data_input_ended[0] <= True;
            rg_token_input_ended[0] <= True;
            rg_self_loop_repeat <= 0;
            rg_self_loop_active[1] <= False;
            rg_self_loop_end_pending[1] <= False;
        end

        Bool small_pool = False;
        UInt#(16) small_repeats = 1;
        UInt#(16) small_length = 2;
        UInt#(32) small_slots = 0;
        UInt#(16) pmu_internal_repeat = 0;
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
            shuffle_setup: shuffle_setup,
            capacity: capacity
        });
    endmethod

`ifdef RTL_FREEZE
    interface memory_masters = pmu.memory_masters;
    method Bool memory_pending = pmu.memory_pending;
    method Bool memory_error = pmu.memory_error || rg_internal_error;
`endif
    interface pmu_out_req_space = pmu.out_req_space;
    interface pmu_out_rsp_space = pmu.out_rsp_space;
    interface pmu_out_dealloc   = pmu.out_dealloc;
    interface pmu_out_upd       = pmu.out_upd;
    interface pmu_out_accum_ack       = pmu.out_accum_ack;
    interface pmu_out_req_data  = pmu.out_req_data;

    interface pmu_in_req_space = pmu.in_req_space;
    interface pmu_in_rsp_space = pmu.in_rsp_space;
    interface pmu_in_dealloc   = pmu.in_dealloc;
    interface pmu_in_upd       = pmu.in_upd;
    interface pmu_in_accum_ack       = pmu.in_accum_ack;
    interface pmu_in_req_data  = pmu.in_req_data;

    interface pmu_noc_out = pmu.noc_out;
    interface pmu_noc_in  = pmu.noc_in;

    method Bool configuration_pending() = rg_pmu_config_pending;

    method Bool all_outputs_end_token_dequeued();
        return !rg_pmu_config_pending && pmu.streams_empty()
            && rg_data_end_token_acked[1] && rg_ref_end_token_acked[1]
            && rg_data_input_ended[1] && rg_token_input_ended[1];
    endmethod

    method Action print_stats();
        pmu.print_stats();
    endmethod

    method Bool has_remote_output() = pmu.has_remote_output();
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = pmu.set_spill_origin(x, y, cross_dirs);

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
`else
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
import MemoryBackendIfc::*;
import SynthBSV_PMU::*;
import ConfigReg::*;

// The cache backend is selected here, at the single mkBSV_PMU instantiation
// site, so everything above this boundary -- storage-limit accounting,
// self-loop repeat, parallel credit refunds, end-token acking -- is shared
// verbatim between the two backends. Build with -D USE_CACHE_MEMORY.
`ifdef USE_CACHE_MEMORY
import ClientServer::*;
import CacheTypes::*;
import CacheImports::*;
import CachePMU::*;
`ifdef CACHE_TEST_LOCAL_L2
import L2Stub::*;
import Connectable::*;
`endif
`endif

`include "DebugFlags.bsv"

typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

function UInt#(32) smallPoolSlots(BufferizeConfig b);
    Bool scalar_accum = b.rank == 1 && b.accum_rank == tagged Valid 2;
    UInt#(32) minimum = 4;
    if (!scalar_accum) begin
        // Short streams use a bounded pipeline allowance above storage_limit.
        // Preserve room for queued read data, retirement, and pending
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
                && b.storage_limit > 0 && b.storage_limit <= fromInteger(valueOf(SETS))
                && valueOf(FRAMES_PER_SET) >= 2;
endfunction

interface MemoryUnit;
    interface PMUFifoContextIfc fifo_context;
    method Action set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
    // True from set_new_config until the synthesized PMU has applied it. Every
    // lane is held meanwhile; fixtures that time their inputs wait on this.
    (* always_ready *)
    method Bool configuration_pending();
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();
    // Input ownership only. Internal reference replay still belongs to this
    // PMU's output context and may continue after the group's IO front end
    // changes SID. This does NOT authorize reconfiguring the PMU itself.
    (* always_ready *)
    method Bool external_inputs_closed();

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) pmu_out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) pmu_out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  pmu_out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      pmu_out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits))      pmu_out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  pmu_out_req_data;

    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) pmu_in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) pmu_in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  pmu_in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      pmu_in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits))      pmu_in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  pmu_in_req_data;

    interface Get#(PMUNocBits) pmu_noc_out;
    interface Put#(PMUNocBits) pmu_noc_in;

`ifdef USE_CACHE_MEMORY
    // Line-granular port to the chip-wide L2. ModernHeteroSystem gathers one
    // of these per PMU tile into mkL2Subsystem's pmu_ports. Absent on the
    // linked-storage backend, which reaches off-chip through its own spill
    // path rather than through a shared hierarchy.
    interface Client#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE)) toL2;
`endif

    method Action print_stats();
    method Bool has_remote_output();
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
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
    Vector#(NUM_DIRS, Bool) neighbor_flags
) (MemoryUnit);
    let unit <- mkMemoryUnitWithPoolPolicy(input_fifos, output_fifos, my_id,
        x, y, stage_position, neighbor_flags, True);
    return unit;
endmodule

// IO-group prefetch shares this SRAM with older execution. Fixed warm-up pools
// would hold empty pages away from the independent load scheduler. Use the
// existing general allocator there; ordinary/MMU groups retain their pool.
module mkMemoryUnitWithPoolPolicy#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) input_fifos,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) output_fifos,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Int#(32) x,
    Int#(32) y,
    Bit#(4) stage_position,
    Vector#(NUM_DIRS, Bool) neighbor_flags,
    Bool allowSmallPool
) (MemoryUnit);

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) rg_pmu_config_pending <- mkReg(False);
    Reg#(Maybe#(GlobalPortID)) fifo_input_owner <- mkReg(tagged Invalid);
    Reg#(Bool) fifo_output <- mkReg(False);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_fifo_out_idx <- mkReg(0);
    Reg#(Bool) rg_fifo_end_acked[2] <- mkCReg(2, True);
    Reg#(Bool) fifo_replay_input_pending <- mkReg(False);
    Reg#(Bool) rg_pmu_config_selected <- mkReg(False);

    Reg#(UInt#(TLog#(NUM_PORTS))) rg_data_in_idx   <- mkReg(0);
    Reg#(Maybe#(UInt#(TLog#(NUM_PORTS)))) rg_token_in_idx  <- mkReg(tagged Invalid);
    Reg#(Maybe#(UInt#(TLog#(NUM_PORTS)))) rg_token_out_idx <- mkReg(tagged Invalid);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_data_out_idx  <- mkReg(1);

    PulseWire reconfiguring <- mkPulseWire;
    // storage_limit accounting and admission live in mkSynthBSV_PMU, where the
    // PMU's final-read refund is visible in the cycle it happens; this unit
    // derives the per-configuration parameters (SynthPMUCapacityConfig).
    Reg#(Bool) rg_passthrough_mode <- mkConfigReg(False);
    // Optional bounded FIFO mode. 0x8000_NNNN in the otherwise ignored
    // passthrough storage_limit opts in without changing the instruction ABI.
    // Legacy passthrough configurations retain their unbounded-spill contract.
    Reg#(UInt#(16)) rg_pt_tile_limit <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_pt_live_tiles <- mkReg(0);
    PulseWire pt_tile_stored <- mkPulseWire;
    PulseWire pt_tile_drained <- mkPulseWire;
    rule count_passthrough_tiles (!reconfiguring);
        if (pt_tile_drained && !pt_tile_stored && rg_pt_live_tiles == 0)
            $fatal(1, "Bounded passthrough capacity underflow");
        if (pt_tile_stored && !pt_tile_drained)
            rg_pt_live_tiles <= rg_pt_live_tiles + 1;
        else if (pt_tile_drained && !pt_tile_stored)
            rg_pt_live_tiles <= rg_pt_live_tiles - 1;
        if (rg_pt_tile_limit != 0 && rg_pt_live_tiles > rg_pt_tile_limit)
            $fatal(1, "Bounded passthrough capacity overflow");
    endrule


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
    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Bool) rg_shuffle <- mkConfigReg(False);
    Reg#(Maybe#(StopToken)) rg_accum_rank <- mkReg(tagged Invalid);
    Reg#(Bool) rg_data_end_token_acked[2] <- mkCReg(2, True);
    Reg#(Bool) rg_ref_end_token_acked[2] <- mkCReg(2, True);
    // Output closure can precede the returned reference End in a routed loop.
    // Completion must also retire both inputs before the scheduler changes SID.
    Reg#(Bool) rg_data_input_ended[2] <- mkCReg(2, True);
    Reg#(Bool) rg_token_input_ended[2] <- mkCReg(2, True);

    Reg#(UInt#(16)) rg_self_loop_repeat <- mkReg(0);
    Array#(Reg#(UInt#(16))) rg_self_loop_counter <- mkCReg(2, 0);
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

    // Internal replay and self-draining passthrough own no external token
    // FIFO. Ignoring token indices in these modes also keeps an aliased data
    // End from being consumed by both the data and external-token rules.
    function Bool isExternalTokenInput(ChannelMessage cm);
        return !rg_passthrough_mode && rg_self_loop_repeat == 0 && ((rg_shuffle ? isMyTile(cm) : isMyRef(cm)) || isMyEndToken(cm));
    endfunction

    // When a prefetched IO stream in this unit's FIFO context targets the
    // configured PMU's token/index input port (e.g. Tag_Shuffle index_input_idx),
    // route pmu.fifo_data_out directly into pmu.token_in instead of bypassing to
    // output_fifos[rg_fifo_out_idx].
    Bool fifo_feeds_token_in = fifo_output && configured == CONFIGURED
        && rg_self_loop_repeat == 0
        && rg_token_in_idx == tagged Valid rg_fifo_out_idx;

    // Read external FIFO contents independently of internal token presentation.
    // This avoids coupling token replay to FIFO forwarding/dequeue scheduling.
    Wire#(Maybe#(ChannelMessageBits)) w_external_token <- mkDWire(tagged Invalid);
    Wire#(Bool) w_fifo_token_offered <- mkDWire(False);
    Wire#(Bool) w_fifo_token_is_end <- mkDWire(False);
    PulseWire pw_fifo_ack_token <- mkPulseWire;
    PulseWire pw_fifo_ack_pass <- mkPulseWire;
    rule drive_fifo_data_out_ack (pw_fifo_ack_token || pw_fifo_ack_pass);
        pmu.fifo_data_out.ack;
    endrule
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule present_external_token (configured == CONFIGURED
                                     && rg_self_loop_repeat == 0
                                     && !fifo_feeds_token_in
                                     && rg_token_in_idx == tagged Valid fromInteger(i)
                                     && input_fifos[i].notEmpty);
            ChannelMessage cm = unpack(input_fifos[i].first);
            if (isExternalTokenInput(cm))
                w_external_token <= tagged Valid input_fifos[i].first;
        endrule
    end

    rule attach_token_input (!reconfiguring && configured == CONFIGURED
                             && (rg_self_loop_active[1] || rg_self_loop_end_pending[1]
                                 || isValid(w_external_token)
                                 || (fifo_feeds_token_in && isValid(pmu.fifo_data_out.dataout))));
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
        end else if (fifo_feeds_token_in &&& pmu.fifo_data_out.dataout matches tagged Valid .bits) begin
            pmu.token_in.datain(bits);
            w_fifo_token_offered <= True;
            w_fifo_token_is_end <= channel_message_inner_stream_end(unpack(bits));
        end
    endrule

    // Observe pipeline FIFO heads before either consumer runs. A forwarding
    // guard that reads the selected data FIFO directly conflicts with its
    // same-cycle dequeue on production CReg FIFOs, even when bypass is disabled.
    // These wires preserve the pre-dequeue head without adding a clock of delay.
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessageBits))) w_input_head <- replicateM(mkDWire(tagged Invalid));
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule classify_input_head (input_fifos[i].notEmpty);
            w_input_head[i] <= tagged Valid input_fifos[i].first;
        endrule
    end

`ifdef IO_PMU_TRACE
    Reg#(UInt#(32)) fifo_occupancy_snapshot[2] <- mkCReg(2, 0);
    rule trace_fifo_occupancy;fifo_occupancy_snapshot[0]<=pmu.fifo_context.occupied_and_reserved;endrule
`endif
    Vector#(NUM_PORTS, Wire#(Bool)) w_fifo_input <- replicateM(mkDWire(False));
    for(Integer lane=0;lane<valueOf(NUM_PORTS);lane=lane+1) begin
        rule classify_fifo_owner;
            ChannelMessage m=unpack(fromMaybe(0,w_input_head[lane]));
            w_fifo_input[lane] <= isValid(fifo_input_owner)
                && fromMaybe(?,fifo_input_owner).pid==fromInteger(lane)
                && isValid(w_input_head[lane]) && m.id.sid==fromMaybe(?,fifo_input_owner).sid;
        endrule
    end
    function Bool isFifoInput(Integer lane);
        return w_fifo_input[lane];
    endfunction
    Wire#(Maybe#(LocalPortID)) offered_fifo_lane <- mkDWire(tagged Invalid);
    PulseWire offered_linked_data <- mkPulseWire;
    // FIFO ownership excludes all forwarding/legacy input consumers below.
    // Declare the disjoint dequeue paths so an input ACK cannot acquire an
    // artificial priority edge to the independent PMU output ACK.
    rule accept_fifo_input(isValid(offered_fifo_lane) && pmu.fifo_data_in.accept);
        Bool accepted_end=False;
        for(Integer i=0;i<valueOf(NUM_PORTS);i=i+1) if(offered_fifo_lane==tagged Valid fromInteger(i)) begin
            ChannelMessage m=unpack(fromMaybe(?,w_input_head[i]));
            input_fifos[i].deq;
`ifdef IO_PMU_TRACE
            let ticks<-$time;
            $display("DB_STORE cycle=%0d config=%0d port=%0d end=%0d occupied=%0d",ticks/10,m.id.sid.id,i,pack(m.body==tagged Tag_EndToken),fifo_occupancy_snapshot[1]);
`endif
            if(m.body==tagged Tag_EndToken) accepted_end=True;
        end
        if(accepted_end) fifo_input_owner<=tagged Invalid;
    endrule

    // The replaying output context is the normal linked pipeline's producer.
    // Its End is consumed internally, so it must close the same input-lifetime
    // flag as an End accepted through the external normal data port.
    rule close_replay_input(fifo_replay_input_pending && !rg_pmu_config_pending
                            && pmu.fifo_context.output_closed);
        rg_data_input_ended[1]<=True;fifo_replay_input_pending<=False;
    endrule

    // Output-port space for the configured data output, and the resulting
    // bypass decision. attach_data_input and dequeue_and_pass below read the
    // SAME expression, so exactly one of the two paths claims a beat in a cycle.
    Bool pt_out_space = False;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        if (fromInteger(i) == rg_data_out_idx)
            pt_out_space = output_fifos[i].notFull;
    // The head of the data input must be a beat the bypass can actually carry.
    // Without this term the cut-through arm would be eligible while armed even
    // with nothing to move, and a rule that fires without doing work still blocks
    // the rules it conflicts with -- the same livelock shape as the passthrough
    // tail guard in BSV_PMU.bsv. It also keeps the suppression in
    // attach_data_input exact: presentation is withheld only when the bypass is
    // genuinely taking this beat, never leaving a beat claimed by neither path.
    Bool pt_in_ready = False;
    ChannelMessage pt_message = unpack(0);
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        if (fromInteger(i) == rg_data_in_idx && isValid(w_input_head[i])) begin
            ChannelMessage pt_head = unpack(fromMaybe(0, w_input_head[i]));
            pt_message = pt_head;
            pt_in_ready = !isFifoInput(i) && (isMyTile(pt_head) || isMyEndToken(pt_head));
        end
    Bool pt_bypass_now = configured == CONFIGURED && rg_passthrough_mode
                         && rg_pt_bypass_armed && pt_out_space && pt_in_ready;

    // Data presentation must not depend on same-cycle token output capture.
    // Present a tile only when the selected lane has work. An empty or
    // unselected linked engine must leave the shared SRAM available to FIFO.
    Maybe#(ChannelMessageBits) selected_data = w_input_head[rg_data_in_idx];
    ChannelMessage data_head = unpack(fromMaybe(0, selected_data));
    Bool external_on_data = rg_token_in_idx == tagged Valid rg_data_in_idx
                         && isExternalTokenInput(data_head);
    Bool data_capacity = rg_pt_tile_limit == 0 || rg_pt_live_tiles < rg_pt_tile_limit;
    Bool linked_input_ready = (!reconfiguring && configured == CONFIGURED
                            && isValid(selected_data) && !pt_bypass_now && !external_on_data
                            && !w_fifo_input[rg_data_in_idx]
                            && (isMyEndToken(data_head) || (isMyTile(data_head) && data_capacity)));
    for(Integer i=0;i<valueOf(NUM_PORTS);i=i+1) begin
        rule present_fifo_input(isFifoInput(i)
            && pmu.fifo_context.input_owner==tagged Valid fromMaybe(?,fifo_input_owner).sid);
            pmu.fifo_data_in.datain(fromMaybe(?,w_input_head[i]));
            offered_fifo_lane<=tagged Valid fromInteger(i);
        endrule
    end
    rule attach_data_input(linked_input_ready);
        pmu.data_in.datain(fromMaybe(?, selected_data));
        offered_linked_data.send;
    endrule 

    // ================================================================
    // Dequeue data tile: separated from dequeue_and_pass so that
    // token-in / data-out / token-out implicit guards cannot block
    // the data FIFO dequeue.
    // ================================================================
    Bool legacy_data_claim = False;
    for(Integer i=0;i<valueOf(NUM_PORTS);i=i+1) begin
        ChannelMessage cm=unpack(fromMaybe(0,w_input_head[i]));
        if(fromInteger(i)==rg_data_in_idx && isValid(w_input_head[i])
            && !isFifoInput(i) && (isMyTile(cm) || isMyEndToken(cm)))
            legacy_data_claim=True;
    end
    (* conflict_free = "accept_fifo_input, dequeue_data_tile" *)
    rule dequeue_data_tile if (!reconfiguring && configured == CONFIGURED && legacy_data_claim && offered_linked_data && pmu.data_in.accept);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (fromInteger(i) == rg_data_in_idx
                && isValid(w_input_head[i])
                && !isFifoInput(i)
                && (isMyTile(unpack(fromMaybe(?,w_input_head[i])))
                    || isMyEndToken(unpack(fromMaybe(?,w_input_head[i]))))) begin
                ChannelMessage cm = unpack(fromMaybe(?,w_input_head[i]));
                if (isMyEndToken(cm)) begin
                    rg_data_input_ended[1] <= True;
`ifdef IO_PMU_TRACE
                    let ticks <- $time;
                    $display("DB_CORE_INPUT_END cycle=%0d config=%0d", ticks/10, cm.id.sid.id);
`endif
                end
                if (rg_pt_tile_limit != 0 && isMyTile(cm)) pt_tile_stored.send;
                // One beat in the spill path is enough to forbid the bypass for
                // the rest of the stream: see rg_pt_bypass_armed.
                if (rg_passthrough_mode) rg_pt_bypass_armed <= False;
                input_fifos[i].deq;
            end
        end
    endrule


    // A PMU token acceptance must retire its source FIFO in the same cycle.
    // Output forwarding can be blocked by accumulator/end-token rules even
    // when token_in accepts. Coupling the dequeue to that forwarding rule let
    // the PMU accept a reference again on the next cycle (GH #18 accum_chunk).
    (* conflict_free = "dequeue_data_tile, dequeue_external_token" *)
    (* conflict_free = "accept_fifo_input, dequeue_external_token" *)
    rule dequeue_external_token (!reconfiguring && configured == CONFIGURED
                                 && rg_self_loop_repeat == 0
                                 && !fifo_feeds_token_in
                                 && !rg_self_loop_active[1] && !rg_self_loop_end_pending[1]
                                 && pmu.token_in.accept);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (rg_token_in_idx == tagged Valid fromInteger(i) && isValid(w_input_head[i])
                && !isFifoInput(i) && isExternalTokenInput(unpack(fromMaybe(?,w_input_head[i])))) begin
                ChannelMessage cm = unpack(fromMaybe(?,w_input_head[i]));
                if (isMyEndToken(cm)) rg_token_input_ended[1] <= True;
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
            end
            rg_self_loop_counter[1] <= rg_self_loop_counter[1] + 1;
        end else begin
            rg_self_loop_end_pending[1] <= False;
            rg_token_input_ended[1] <= True;
        end
    endrule

    (* conflict_free = "dequeue_data_tile, retire_fifo_token_in" *)
    (* conflict_free = "accept_fifo_input, retire_fifo_token_in" *)
    rule retire_fifo_token_in (!reconfiguring && configured == CONFIGURED
                               && fifo_feeds_token_in
                               && w_fifo_token_offered
                               && pmu.token_in.accept);
        pw_fifo_ack_token.send;
        if (w_fifo_token_is_end) begin
            rg_fifo_end_acked[1] <= True;
            rg_token_input_ended[1] <= True;
            fifo_output <= False;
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
                                    && !fifo_feeds_token_in
                                    && rg_token_in_idx == tagged Valid fromInteger(i)
                                    && input_fifos[i].notEmpty);
            ChannelMessage cm = unpack(input_fifos[i].first);
            w_external_ref[i] <= !isFifoInput(i) && isExternalTokenInput(cm);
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
            Bool has_ref_output = can_forward_ref && rg_token_out_idx == tagged Valid fromInteger(i)
                && output_fifos[i].notFull && isValid(pmu.token_out.dataout);
            Bool has_tile_output = fromInteger(i) == rg_data_out_idx
                && output_fifos[i].notFull && isValid(pmu.data_out.dataout);
            Bool has_fifo_output = fifo_output && !fifo_feeds_token_in && fromInteger(i) == rg_fifo_out_idx
                && output_fifos[i].notFull && isValid(pmu.fifo_data_out.dataout);
            Bool has_passthrough = !isFifoInput(i) && !is_data_in_port && !is_ref_input
                && !has_ref_output && !has_tile_output && !has_fifo_output
                && isValid(w_input_head[i]) && output_fifos[i].notFull;
            // Match actions in dequeue_and_pass, not merely pending inputs.
            has_work = has_work || (has_ref_output && can_forward_ref)
                || has_tile_output || has_fifo_output || has_passthrough;
        end
        return has_work;
    endfunction

    (* conflict_free = "capture_self_loop_token, dequeue_and_pass" *)
    (* conflict_free = "dequeue_data_tile, dequeue_and_pass" *)
    (* conflict_free = "dequeue_external_token, dequeue_and_pass" *)
    // Cut-through and ordinary forwarding share one rule. Separate rules with
    // dynamic port selectors conflict on every pipeline FIFO, even when their
    // configured ports differ, starving unrelated lanes under continuous input.
    (* conflict_free = "accept_fifo_input, dequeue_and_pass" *)
    rule dequeue_and_pass if (!reconfiguring && !rg_pmu_config_pending
                             && (pt_bypass_now || dequeueAndPassHasWork()));

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            Bool is_for_ref_in = w_external_ref[i];
            Bool is_data_in_port = configured == CONFIGURED && (fromInteger(i) == rg_data_in_idx);

            let has_ref_out = (rg_self_loop_repeat == 0 &&& rg_token_out_idx == tagged Valid fromInteger(i) &&& output_fifos[i].notFull &&& isValid(pmu.token_out.dataout));
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.data_out.dataout));
            let has_fifo_out = (fifo_output && !fifo_feeds_token_in &&& fromInteger(i) == rg_fifo_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.fifo_data_out.dataout));

            Bool bypass_input = pt_bypass_now && is_data_in_port;
            Bool bypass_output = pt_bypass_now && fromInteger(i) == rg_data_out_idx;
            if (bypass_input) input_fifos[i].deq;

            // Reserve only the selected output for cut-through. If input and
            // output indices differ, an ordinary message on that output's input
            // waits; all other ports remain eligible in this same cycle.
            if (bypass_output) begin
                ChannelMessage out_cm = pt_message;
                out_cm.id = fromMaybe(out_cm.id, my_id);
                output_fifos[i].enq(pack(out_cm));
                // A fully bypassed stream never reaches PMU end accounting.
                if (channel_message_inner_stream_end(out_cm)) begin
                    rg_data_end_token_acked[1] <= True;
                    rg_data_input_ended[1] <= True;
`ifdef IO_PMU_TRACE
                    let ticks <- $time;
                    $display("DB_CORE_INPUT_END cycle=%0d config=%0d", ticks/10, out_cm.id.sid.id);
`endif
                end
                if (`DEBUG_RMU != 0)
                    $display("[%0t] RMU[%0d,%0d] PT_BYPASS: forwarded %0d -> %0d (end=%0d)",
                             $time, x, y, rg_data_in_idx, i,
                             pack(channel_message_inner_stream_end(out_cm)));
            end else if (is_for_ref_in || has_ref_out || has_tile_out || has_fifo_out) begin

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
                    if (rg_pt_tile_limit != 0 &&& tile_cm.body matches tagged Tag_Data {.payload, .*, .*}
                        &&& payload matches tagged Tag_Tile .*) pt_tile_drained.send;
                    tile_cm.id = fromMaybe(tile_cm.id, my_id);
                    if (channel_message_inner_stream_end(tile_cm)) begin
                        rg_data_end_token_acked[1] <= True;
                        if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] ET: rg_data_end_token_acked set True", $time, x, y);
                    end
                    output_fifos[i].enq(pack(tile_cm));
                    if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] DATA_OUT: enqueued tile to output_fifos[%0d]", $time, x, y, i);
                end else if (has_fifo_out) begin
                    pw_fifo_ack_pass.send;
                    ChannelMessage fifo_cm = unpack(pmu.fifo_data_out.dataout.Valid);
                    fifo_cm.id = fromMaybe(fifo_cm.id, my_id);
                    if (channel_message_inner_stream_end(fifo_cm)) begin
                        rg_fifo_end_acked[1] <= True;
                        fifo_output <= False;
                    end
                    output_fifos[i].enq(pack(fifo_cm));
                end 

            end else if (!isFifoInput(i) && !is_data_in_port && isValid(w_input_head[i]) && output_fifos[i].notFull) begin
                input_fifos[i].deq;
                output_fifos[i].enq(fromMaybe(0, w_input_head[i]));
            end
        end

    endrule

    // ================================================================
    // Configuration methods
    // ================================================================
    method Action set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) new_cfg) if (!rg_pmu_config_pending);
        reconfiguring.send();
        rg_pt_live_tiles <= 0;
        UInt#(16) new_pt_tile_limit = 0;
        configured <= SELECTED_BUT_NOT_CONFIGURED;
        rg_pmu_config_pending <= True;
        rg_pmu_config_selected <= isValid(new_cfg);

        Maybe#(StopToken) new_rank = tagged Invalid;
        Maybe#(UInt#(8)) new_evict_priority = tagged Invalid;
        Maybe#(StopToken) new_accum_rank = tagged Invalid;
        Bool shuffle_enabled = False;
        Maybe#(Tuple3#(StopToken, UInt#(8), ShuffleOffset)) shuffle_setup = tagged Invalid;
        Maybe#(RetileTransposeConfig) retile_transpose_cfg = tagged Invalid;
        // Shuffle and unselected units neither reserve nor refund.
        SynthPMUCapacityConfig capacity = SynthPMUCapacityConfig {
            limit: maxBound, unit: 1, tiles: False, rank: 0, accum: False,
            exempt: True, refunds: False, pool: False };
        if (new_cfg matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Shuffle .sh: begin
                    if (sh.data_input_idx == sh.index_input_idx)
                        $fatal(1, "shuffle data and index inputs must use distinct ports");
                    shuffle_enabled = True;
                    shuffle_setup = tagged Valid tuple3(sh.logical_rank, sh.num_buckets, sh.index_offset);
                    rg_data_in_idx <= sh.data_input_idx;
                    rg_token_in_idx <= tagged Valid sh.index_input_idx;
                    rg_data_out_idx <= sh.data_output_idx;
                    rg_token_out_idx <= tagged Valid sh.index_output_idx;
                    if (sh.data_output_idx == sh.index_output_idx)
                        $fatal(1, "shuffle data and index outputs must use distinct ports");
                    rg_passthrough_mode <= False;
                    rg_pt_bypass_armed <= False;
                    rank <= sh.rank;
                    new_rank = tagged Valid sh.rank;
                    new_evict_priority = sh.evict_priority;
                    rg_accum_rank <= tagged Invalid;
                    rg_self_loop_repeat <= 0;
                    rg_self_loop_active[1] <= False;
                    rg_self_loop_end_pending[1] <= False;
                    rg_data_end_token_acked[0] <= False;
                    rg_ref_end_token_acked[0] <= False;
                    rg_data_input_ended[0] <= False;
                    rg_token_input_ended[0] <= False;
                end
                tagged Tag_RetileTranspose .rt: begin
                    retile_transpose_cfg = tagged Valid rt;
                    rg_data_in_idx <= rt.data_input_idx;
                    rg_token_in_idx <= tagged Invalid;
                    rg_data_out_idx <= rt.data_output_idx;
                    rg_token_out_idx <= tagged Invalid;
                    rg_passthrough_mode <= False;
                    rg_pt_bypass_armed <= False;
                    rank <= rt.rank;
                    new_rank = tagged Valid rt.rank;
                    rg_accum_rank <= tagged Invalid;
                    rg_self_loop_repeat <= 0;
                    rg_self_loop_active[1] <= False;
                    rg_self_loop_end_pending[1] <= False;
                    rg_data_end_token_acked[0] <= False;
                    rg_ref_end_token_acked[0] <= True;
                    rg_data_input_ended[0] <= False;
                    rg_token_input_ended[0] <= True;
                end
                tagged Tag_Bufferize .buff: begin
                    if (buff.passthrough && (buff.storage_limit >> 16) == 32'h8000) begin
                        UInt#(16) limit = truncate(buff.storage_limit);
                        if (limit == 0 || limit > fromInteger(valueOf(MAX_ENTRIES)))
                            $fatal(1, "Bounded passthrough tile limit exceeds physical PMU capacity %0d", valueOf(MAX_ENTRIES));
                        new_pt_tile_limit = limit;
                    end
                    rg_data_in_idx   <= buff.data_input_idx;
                    rg_token_in_idx  <= buff.passthrough ? tagged Invalid : buff.token_input_idx;
                    rg_token_out_idx <= buff.passthrough ? tagged Invalid : buff.token_output_idx;
                    rg_data_out_idx  <= buff.data_output_idx;
                    if (!buff.passthrough && buff.storage_limit == 0)
                        $fatal(1, "Bufferize storage_limit must be positive");
                    if (!buff.passthrough && !isValid(buff.accum_rank)
                        &&& buff.parallel matches tagged Valid .pc) begin
                        UInt#(32) heads = zeroExtend(pc.mode == Linear_To_Blocked
                                                    ? pc.rows_per_mgroup : pc.n);
                        StopToken matrix_rank = pc.mode == Linear_To_Blocked ? 4 : 2;
                        UInt#(32) minimum = (buff.repeat_cfg.count > 1
                                            && buff.repeat_cfg.rank >= matrix_rank)
                                            ? heads * zeroExtend(pc.m) : heads;
                        if (buff.storage_limit < minimum)
                            $fatal(1, "Bufferize storage_limit=%0d below parallel atomic-group minimum=%0d",
                                   buff.storage_limit, minimum);
                    end
                    StopToken cr = buff.rank;
                    if (!buff.passthrough) begin
                        if (buff.parallel matches tagged Valid .pc)
                            cr = pc.mode == Linear_To_Blocked ? 1 : 2;
                        if (buff.accum_rank matches tagged Valid .ar)
                            cr = isValid(buff.parallel) ? ar : (ar >= 2 ? ar - 1 : 1);
                    end
                    // Retile units have a fixed length from ParallelConfig, so
                    // their capacity is counted in tiles: a unit starts only if
                    // a whole unit fits, then each stored tile reserves one and
                    // each final-pass read returns one.
                    Bool tile_capacity = False;
                    UInt#(32) unit = 1;
                    UInt#(32) unit_count = buff.storage_limit;
                    if (!buff.passthrough && !isValid(buff.accum_rank)
                        &&& buff.parallel matches tagged Valid .pc) begin
                        tile_capacity = True;
                        unit = zeroExtend(pc.cols_per_chunk)
                            * zeroExtend(pc.mode == Linear_To_Blocked ? pc.n : pc.rows_per_mgroup);
                        if (unit == 0)
                            $fatal(1, "Bufferize parallel unit must hold at least one tile");
                        // One unit beyond the atomic group fully overlaps store
                        // and read. More only races stores against the reads.
                        UInt#(32) heads = zeroExtend(pc.mode == Linear_To_Blocked
                                                     ? pc.rows_per_mgroup : pc.n);
                        StopToken matrix_rank = pc.mode == Linear_To_Blocked ? 4 : 2;
                        UInt#(32) atomic = (buff.repeat_cfg.count > 1
                                            && buff.repeat_cfg.rank >= matrix_rank)
                                           ? heads * zeroExtend(pc.m) : heads;
                        unit_count = min(buff.storage_limit, atomic + 1);
                    end
                    // Passthrough ignores storage_limit and holds no reservation:
                    // it spills rather than backpressuring its producer
                    // (credit-less cross-chip use). External-loop accumulation
                    // also ignores it: its consumer may retain arbitrarily many
                    // results before returning any reference.
                    Bool external_accum = !buff.passthrough && isValid(buff.accum_rank)
                        && buff.repeat_cfg.count == 0;
                    UInt#(64) unit_limit = zeroExtend(unit_count) * zeroExtend(unit);
                    capacity = SynthPMUCapacityConfig {
                        limit: (allowSmallPool && useSmallPool(buff)) ? smallPoolSlots(buff)
                            : (unit_limit > zeroExtend(UInt#(32)'(maxBound)) ? maxBound : truncate(unit_limit)),
                        unit: unit,
                        tiles: tile_capacity,
                        rank: cr,
                        accum: !buff.passthrough && isValid(buff.accum_rank),
                        exempt: buff.passthrough || external_accum,
                        refunds: !external_accum,
                        pool: (allowSmallPool && useSmallPool(buff)) };
                    rg_passthrough_mode  <= buff.passthrough;
                    rg_pt_bypass_armed <= buff.passthrough;
                    rank             <= buff.rank;
                    new_evict_priority = buff.evict_priority;
                    new_rank          = tagged Valid buff.rank;
                    new_accum_rank    = buff.accum_rank;
                    rg_accum_rank     <= buff.passthrough ? tagged Invalid : buff.accum_rank;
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
            rg_passthrough_mode <= False;
            rg_pt_bypass_armed <= False;
            rg_data_end_token_acked[0] <= True;
            rg_ref_end_token_acked[0] <= True;
            rg_data_input_ended[0] <= True;
            rg_token_input_ended[0] <= True;
            rg_self_loop_repeat <= 0;
            rg_self_loop_active[1] <= False;
            rg_self_loop_end_pending[1] <= False;
        end
        rg_pt_tile_limit <= new_pt_tile_limit;

        Bool small_pool = False;
        UInt#(16) small_repeats = 1;
        UInt#(16) small_length = 2;
        UInt#(32) small_slots = 0;
        UInt#(16) pmu_internal_repeat = 0;
        StopToken pmu_repeat_rank = 0;
        Bool pmu_repeat_promotes = False;
        Maybe#(ParallelConfig) pmu_parallel = tagged Invalid;
        Bool pmu_accum_reduces_t_st = False;
        Bool pmu_token_promotes_t_st = False;
        Bool pmu_passthrough = False;
        if (new_cfg matches tagged Valid .cfg2 &&& cfg2 matches tagged Tag_Bufferize .b2) begin
            pmu_passthrough = b2.passthrough;
            small_pool = allowSmallPool && useSmallPool(b2);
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
            shuffle_setup: shuffle_setup,
            retile_transpose_cfg: retile_transpose_cfg,
            capacity: capacity
        });
    endmethod

    interface PMUFifoContextIfc fifo_context;
        method Action enable_reservations();pmu.fifo_context.enable_reservations;endmethod
        method Action reservation_demand(Bool needed);pmu.fifo_context.reservation_demand(needed);endmethod
        method UInt#(32) available=pmu.fifo_context.available;
        method Action reserve();pmu.fifo_context.reserve;endmethod
        method Action configure_input(GlobalPortID owner);
            pmu.fifo_context.configure_input(owner);fifo_input_owner<=tagged Valid owner;
        endmethod
        method Bool can_configure_input(StreamID sid)=pmu.fifo_context.can_configure_input(sid);
        method Action configure_output(GlobalPortID owner, Bool replay) if(!rg_pmu_config_pending);
            pmu.fifo_context.configure_output(owner,replay);
            fifo_replay_input_pending<=replay;
            if(!replay) begin
                fifo_output<=True;
                rg_fifo_out_idx<=truncate(owner.pid);
                rg_fifo_end_acked[0]<=False;
            end else begin
                fifo_output<=False;
                rg_fifo_end_acked[0]<=True;
            end
        endmethod
        method Bool input_closed=pmu.fifo_context.input_closed;
        method Bool output_closed=pmu.fifo_context.output_closed;
        method Maybe#(StreamID) input_owner=pmu.fifo_context.input_owner;
        method UInt#(32) occupied_and_reserved=pmu.fifo_context.occupied_and_reserved;
        method UInt#(32) output_released=pmu.fifo_context.output_released;
        method Action set_ooo_tail_drop(Bool en); pmu.fifo_context.set_ooo_tail_drop(en); endmethod
        method Action in_order_demand(Bool needed); pmu.fifo_context.in_order_demand(needed); endmethod
        method Action set_can_rewind(Bool ok); pmu.fifo_context.set_can_rewind(ok); endmethod
        method Action ooo_victim(Maybe#(StreamID) victim_sid); pmu.fifo_context.ooo_victim(victim_sid); endmethod
        method ActionValue#(Tuple2#(StreamID, UInt#(16))) drop_ooo_tail_page() = pmu.fifo_context.drop_ooo_tail_page();
        method UInt#(32) pages_allocated() = pmu.fifo_context.pages_allocated();
        method Bool ooo_drop_pending() = pmu.fifo_context.ooo_drop_pending();
    endinterface
    interface pmu_out_req_space = pmu.out_req_space;
    interface pmu_out_rsp_space = pmu.out_rsp_space;
    interface pmu_out_dealloc   = pmu.out_dealloc;
    interface pmu_out_upd       = pmu.out_upd;
    interface pmu_out_accum_ack       = pmu.out_accum_ack;
    interface pmu_out_req_data  = pmu.out_req_data;

    interface pmu_in_req_space = pmu.in_req_space;
    interface pmu_in_rsp_space = pmu.in_rsp_space;
    interface pmu_in_dealloc   = pmu.in_dealloc;
    interface pmu_in_upd       = pmu.in_upd;
    interface pmu_in_accum_ack       = pmu.in_accum_ack;
    interface pmu_in_req_data  = pmu.in_req_data;

    interface pmu_noc_out = pmu.noc_out;
    interface pmu_noc_in  = pmu.noc_in;

    method Bool configuration_pending() = rg_pmu_config_pending;

`ifdef USE_CACHE_MEMORY
    interface toL2 = pmu.toL2;
`endif

    method Bool all_outputs_end_token_dequeued();
        return !rg_pmu_config_pending && pmu.streams_empty()
            && rg_data_end_token_acked[1] && rg_ref_end_token_acked[1]
            && rg_data_input_ended[1] && rg_token_input_ended[1]
            && !fifo_output && rg_fifo_end_acked[1];
    endmethod

    method Bool external_inputs_closed();
        return !rg_pmu_config_pending && rg_data_input_ended[1]
            && (rg_token_input_ended[1] || rg_self_loop_repeat > 0);
    endmethod

    method Action print_stats();
        pmu.print_stats();
    endmethod

    method Bool has_remote_output() = pmu.has_remote_output();
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = pmu.set_spill_origin(x, y, cross_dirs);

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
`endif
