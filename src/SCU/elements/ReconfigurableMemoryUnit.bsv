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
    Reg#(Int#(32)) rank_count[3] <- mkCReg(3, 0);
    Reg#(UInt#(32)) storage_limit <- mkConfigReg(0);
    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Maybe#(StopToken)) rg_accum_rank <- mkReg(tagged Invalid);
    Reg#(Bool) rg_data_end_token_acked[2] <- mkCReg(2, True);
    Reg#(Bool) rg_ref_end_token_acked[2] <- mkCReg(2, True);

    Reg#(UInt#(8)) rg_self_loop_repeat <- mkReg(0);
    Reg#(UInt#(8)) rg_self_loop_counter <- mkReg(0);
    Reg#(Bool) rg_self_loop_active <- mkReg(False);
    Reg#(ChannelMessageBits) rg_self_loop_token <- mkRegU;

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    BSV_PMU_IFC pmu <- mkBSV_PMU(
        unpack(truncate(pack(x))), unpack(truncate(pack(y))), neighbor_flags, stage_position);

    rule drive_pmu_credit_grants;
        pmu.offchip_read_credit_grant(oc_rd_grant_w);
        pmu.offchip_write_credit_grant(oc_wr_grant_w);
    endrule

    InnerPosition my_stage = unpack(zeroExtend(stage_position));

    function Bool isMyTile(ChannelMessage cm);
        if (cm.body matches tagged Tag_Inner {.d, .st, .ic, .et}
            &&& isValid(my_id)
            &&& cm.id.sid == fromMaybe(?, my_id).sid
            &&& ic == my_stage
            &&& d matches tagged Tag_Tile .t)
            return True;
        else
            return False;
    endfunction

    function Bool isMyRef(ChannelMessage cm);
        if (cm.body matches tagged Tag_Inner {.d, .st, .ic, .et}
            &&& isValid(my_id)
            &&& cm.id.sid == fromMaybe(?, my_id).sid
            &&& ic == my_stage
            &&& d matches tagged Tag_Ref .r)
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

            let has_ref_out = (fromInteger(i) == rg_token_out_idx &&& output_fifos[i].notFull);
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull);

            if (rg_self_loop_active && configured == CONFIGURED && fromInteger(i) == rg_token_in_idx) begin
                ChannelMessage cm = unpack(rg_self_loop_token);
                if (cm.body matches tagged Tag_Inner {.inner_data, .st, .sp, .et}
                    &&& inner_data matches tagged Tag_Ref {.addr, .old_dealloc}) begin
                    Bool is_last = (rg_self_loop_counter == rg_self_loop_repeat - 1);
                    Data new_data = tagged Tag_Ref tuple2(addr, is_last);
                    StopToken new_st = is_last ? st + 1 : 0;
                    EndToken new_et = is_last ? et : 0;
                    ChannelMessage new_cm = ChannelMessage {
                        body: tagged Tag_Inner tuple4(new_data, new_st, sp, new_et),
                        id: cm.id,
                        ctr: cm.ctr
                    };
                    pmu.token_in.datain(pack(new_cm));
                end
            end else if (is_for_ref_in) begin 
                pmu.token_in.datain(input_fifos[i].first);
            end else if (is_for_tile_in && rank_count[1] <= unpack(zeroExtend(pack(storage_limit)))) begin 
                pmu.data_in.datain(input_fifos[i].first);
            end
        end 
    endrule 

    rule dequeue_and_pass if (!reconfiguring);
        Int#(32) new_rank_count = rank_count[2];
    
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            let is_for_ref_in = configured == CONFIGURED && (fromInteger(i) == rg_token_in_idx &&& input_fifos[i].notEmpty &&& isMyRef(unpack(input_fifos[i].first)));
            let is_for_tile_in = configured == CONFIGURED && (fromInteger(i) == rg_data_in_idx &&& input_fifos[i].notEmpty &&& isMyTile(unpack(input_fifos[i].first)));

            let has_ref_out = (fromInteger(i) == rg_token_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.token_out.dataout));
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.data_out.dataout));

            let self_loop_ref_in = rg_self_loop_active && configured == CONFIGURED && fromInteger(i) == rg_token_in_idx;

            if (self_loop_ref_in || is_for_ref_in || is_for_tile_in || has_ref_out || has_tile_out) begin 
                
                if (is_for_tile_in && pmu.data_in.accept) begin
                    ChannelMessage cm = unpack(input_fifos[i].first);
                    if (cm.body matches tagged Tag_Inner {.inner_data, .st, .sp, .end_token} &&& st >= rank) begin
                        Bool is_accum_fill = False;
                        if (rg_accum_rank matches tagged Valid .ar &&& st < ar)
                            is_accum_fill = True;
                        if (!is_accum_fill)
                            new_rank_count = new_rank_count + 1;
                    end
                    input_fifos[i].deq;
                end else if (self_loop_ref_in && pmu.token_in.accept) begin
                    if (rg_self_loop_counter == rg_self_loop_repeat - 1) begin
                        rg_self_loop_active <= False;
                        ChannelMessage orig_cm = unpack(rg_self_loop_token);
                        if (orig_cm.body matches tagged Tag_Inner {.inner_data, .st, .sp, .et}
                            &&& inner_data matches tagged Tag_Ref {.r, .deallocate} &&& deallocate)
                            new_rank_count = new_rank_count - 1;
                    end
                    rg_self_loop_counter <= rg_self_loop_counter + 1;
                end else if (is_for_ref_in && pmu.token_in.accept) begin 
                    ChannelMessage cm = unpack(input_fifos[i].first);
                    if (cm.body matches tagged Tag_Inner {.inner_data, .st, .sp, .end_token} &&& inner_data matches tagged Tag_Ref {.r, .deallocate} &&& deallocate) begin 
                        new_rank_count = new_rank_count - 1;
                    end 
                    input_fifos[i].deq;
                end 
                
                if (has_ref_out && rg_self_loop_repeat > 0 && !rg_self_loop_active) begin
                    pmu.token_out.ack;
                    ChannelMessage ref_cm = unpack(pmu.token_out.dataout.Valid);
                    ref_cm.id = fromMaybe(ref_cm.id, my_id);
                    if (channel_message_inner_stream_end(ref_cm)) begin
                        rg_ref_end_token_acked[1] <= True;
                        if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] ET: rg_ref_end_token_acked set True (self-loop)", $time, x, y);
                    end
                    rg_self_loop_token <= pack(ref_cm);
                    rg_self_loop_active <= True;
                    rg_self_loop_counter <= 0;
                    if (`DEBUG_RMU != 0) $display("[%0t] RMU[%0d,%0d] SELF_LOOP: captured token_out, repeat=%0d", $time, x, y, rg_self_loop_repeat);
                end else if (has_ref_out && rg_self_loop_repeat == 0) begin 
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
                ChannelMessage cm_i = unpack(input_fifos[i].first);
                if (cm_i.body matches tagged Tag_Inner {.inner_data, .st, .sp, .end_token} 
                &&& isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid &&& sp == my_stage) begin
                    let next_tuple = tuple4(inner_data, st, my_stage + 1, end_token);
                    output_fifos[i].enq(pack(ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: my_id.Valid
                    }));
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first);
                end 
            end
        end

        rank_count[2] <= new_rank_count;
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
                    if (`DEBUG_RMU != 0) $display("For sid: %d, pid: %d, storing rank_count[0] to %d", fromMaybe(?, my_id).sid.id, fromMaybe(?, my_id).pid, rank_count[0]);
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
                    // If self_loop_repeat > 1, move repeat logic into BSV_PMU
                    // RMU only needs 1 injection to trigger the first read
                    if (buff.self_loop_repeat > 1) begin
                        rg_self_loop_repeat <= 1;
                    end else begin
                        rg_self_loop_repeat <= buff.self_loop_repeat;
                    end
                    rg_self_loop_active <= False;

                    rank_count[0] <= 0;
                    configured <= CONFIGURED;
                    rg_data_end_token_acked[0] <= False;
                    rg_ref_end_token_acked[0] <= False;
                end
            endcase
        end else begin
            configured <= NOT_SELECTED;
            rg_data_end_token_acked[0] <= True;
            rg_ref_end_token_acked[0] <= True;
            rg_self_loop_repeat <= 0;
            rg_self_loop_active <= False;
        end

        UInt#(8) pmu_internal_repeat = 0;
        if (new_cfg matches tagged Valid .cfg2 &&& cfg2 matches tagged Tag_Bufferize .b2
            &&& b2.self_loop_repeat > 1)
            pmu_internal_repeat = b2.self_loop_repeat;
        pmu.reconfigure(new_rank, new_evict_priority, new_accum_rank, pmu_internal_repeat);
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
