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

typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

interface MemoryUnit;
    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
    method Action set_state(Maybe#(ReconfigurableMemoryUnitState) st);
    method Action set_default_config();
    method Bool active();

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

    BSV_PMU_IFC pmu <- mkBSV_PMU(
        unpack(truncate(pack(x))), unpack(truncate(pack(y))), neighbor_flags, stage_position);

    InnerPosition my_stage = unpack(zeroExtend(stage_position));

    function Bool isMyInner(ChannelMessage cm);
        if (cm.body matches tagged Tag_Inner {.d, .st, .ic, .et}
            &&& isValid(my_id)
            &&& cm.id.sid == fromMaybe(?, my_id).sid
            &&& ic == my_stage)
            return True;
        else
            return False;
    endfunction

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

    function Bool isDealloc(ChannelMessage cm);
        return tpl_2(tpl_1(cm.body.Tag_Inner).Tag_Ref);
    endfunction

    // ================================================================
    // Data_in: present data to PMU (fires first)
    // ================================================================

    rule attach_inputs if (!reconfiguring);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            let is_for_ref_in = (fromInteger(i) == rg_token_in_idx &&& input_fifos[i].notEmpty &&& isMyRef(unpack(input_fifos[i].first)));
            let is_for_tile_in = (fromInteger(i) == rg_data_in_idx &&& input_fifos[i].notEmpty &&& isMyTile(unpack(input_fifos[i].first)));

            let has_ref_out = (fromInteger(i) == rg_token_out_idx &&& output_fifos[i].notFull);
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull);

            if (is_for_ref_in) begin 
                pmu.token_in.datain(input_fifos[i].first);
            end else if (is_for_tile_in && rank_count[1] <= unpack(zeroExtend(pack(storage_limit)))) begin 
                pmu.data_in.datain(input_fifos[i].first);
            end
        end 
    endrule 

    rule dequeue_and_pass if (!reconfiguring);
        Int#(32) new_rank_count = rank_count[2];
    
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            let is_for_ref_in = (fromInteger(i) == rg_token_in_idx &&& input_fifos[i].notEmpty &&& isMyRef(unpack(input_fifos[i].first)));
            let is_for_tile_in = (fromInteger(i) == rg_data_in_idx &&& input_fifos[i].notEmpty &&& isMyTile(unpack(input_fifos[i].first)));

            let has_ref_out = (fromInteger(i) == rg_token_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.token_out.dataout));
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.data_out.dataout));

            if (is_for_ref_in || is_for_tile_in || has_ref_out || has_tile_out) begin 
                
                if (is_for_tile_in && pmu.data_in.accept) begin 
                    ChannelMessage cm = unpack(input_fifos[i].first);
                    if (cm.body matches tagged Tag_Inner {.inner_data, .st, .sp, .end_token} &&& zeroExtend(st) >= rank) begin 
                        new_rank_count = new_rank_count + 1;
                        $display("Incrementing rank_count for channelmessage %s", fshow(cm));
                    end 
                    input_fifos[i].deq;
                end else if (is_for_ref_in && pmu.token_in.accept) begin 
                    ChannelMessage cm = unpack(input_fifos[i].first);
                    if (cm.body matches tagged Tag_Inner {.inner_data, .st, .sp, .end_token} &&& inner_data matches tagged Tag_Ref {.r, .deallocate} &&& deallocate) begin 
                        new_rank_count = new_rank_count - 1;
                        $display("Decrementing rank_count for channelmessage %s", fshow(cm));
                    end 
                    input_fifos[i].deq;
                end 
                
                if (has_ref_out) begin 
                    pmu.token_out.ack;
                    ChannelMessage ref_cm = unpack(pmu.token_out.dataout.Valid);
                    ref_cm.id = fromMaybe(ref_cm.id, my_id);
                    output_fifos[i].enq(pack(ref_cm));
                end else if (has_tile_out) begin 
                    pmu.data_out.ack;
                    ChannelMessage tile_cm = unpack(pmu.data_out.dataout.Valid);
                    tile_cm.id = fromMaybe(tile_cm.id, my_id);
                    output_fifos[i].enq(pack(tile_cm));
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

    rule display_rank_count if (my_id matches tagged Valid .id);
        $display("For SID: %d, rank_count: %d", id.sid.id, rank_count[2]);
    endrule 

    // ================================================================
    // Configuration methods
    // ================================================================
    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) new_cfg);
        reconfiguring.send();
        Maybe#(ReconfigurableMemoryUnitState) state = tagged Invalid;

        Maybe#(UInt#(32)) new_rank = tagged Invalid;
        if (new_cfg matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Bufferize .buff: begin
                    $display("For sid: %d, pid: %d, storing rank_count[0] to %d", fromMaybe(?, my_id).sid.id, fromMaybe(?, my_id).pid, rank_count[0]);
                    rg_data_in_idx   <= buff.data_input_idx;
                    rg_token_in_idx  <= buff.token_input_idx;
                    rg_token_out_idx <= buff.token_output_idx;
                    rg_data_out_idx  <= buff.data_output_idx;
                    storage_limit    <= buff.storage_limit;
                    rank             <= buff.rank;
                    new_rank          = tagged Valid unpack(extend(pack(buff.rank)));

                    rank_count[0] <= 0;
                    configured <= SELECTED_BUT_NOT_CONFIGURED;
                end
            endcase
        end else
            configured <= NOT_SELECTED;

        
        PMUSavedState pmu_st <- pmu.reconfigure(new_rank);

        if (configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Bufferize BufferizeState {
                rank_count: rank_count[0],
                pmu_state: pmu_st
            };
        end 

        return state;
    endmethod

    method Action set_state(Maybe#(ReconfigurableMemoryUnitState) st);
        reconfiguring.send();
        if (st matches tagged Valid .state
            &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            case (state) matches
                tagged Tag_Bufferize .bs: begin
                    $display("For sid: %d, pid: %d, restoring rank_count[0] to %d", fromMaybe(?, my_id).sid.id, fromMaybe(?, my_id).pid, bs.rank_count);
                    configured <= CONFIGURED;
                    pmu.restore(bs.pmu_state);
                    rank_count[0] <= bs.rank_count;
                end
            endcase
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            rank_count[0] <= 0;
            configured <= CONFIGURED;
            pmu.set_default();
        end
    endmethod

    method Bool active();
        return pmu.is_active;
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
endmodule

endpackage
