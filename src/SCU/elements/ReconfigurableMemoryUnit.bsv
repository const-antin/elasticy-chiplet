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
    Reg#(UInt#(32)) rank_count[3] <- mkCReg(3, 0);
    Reg#(UInt#(32)) storage_limit <- mkConfigReg(0);
    Reg#(StopToken) rank <- mkReg(0);

    BSV_PMU_IFC pmu <- mkBSV_PMU(
        unpack(truncate(pack(x))), unpack(truncate(pack(y))), neighbor_flags);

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
    rule present_data_in (configured == CONFIGURED &&& !reconfiguring
                          &&& input_fifos[rg_data_in_idx].notEmpty
                          &&& rank_count[2] < storage_limit);
        ChannelMessage cm = unpack(input_fifos[rg_data_in_idx].first);
        if (isMyTile(cm))
            pmu.data_in.datain(input_fifos[rg_data_in_idx].first);
    endrule

    // Data_in: consume on accept (fires after phase7_store)
    rule consume_data_in (configured == CONFIGURED &&& !reconfiguring
                          &&& input_fifos[rg_data_in_idx].notEmpty
                          &&& rank_count[2] < storage_limit
                          &&& pmu.data_in.accept
                          &&& rg_data_in_idx != rg_token_in_idx
                          );
        ChannelMessage cm = unpack(input_fifos[rg_data_in_idx].first);
        input_fifos[rg_data_in_idx].deq;
        if (cm.body matches tagged Tag_Inner {.d, .st, .ic, .et} &&& st >= rank) begin 
            rank_count[2] <= rank_count[2] + 1;
            $display("For sid: %d, pid: %d, incrementing rank_count[2] to %d", fromMaybe(?, my_id).sid.id, fromMaybe(?, my_id).pid, rank_count[2] + 1);
        end 
    endrule

    // ================================================================
    // Token_in: present to PMU
    // ================================================================
    rule present_token_in (configured == CONFIGURED &&& !reconfiguring
                           &&& input_fifos[rg_token_in_idx].notEmpty);
        ChannelMessage cm = unpack(input_fifos[rg_token_in_idx].first);
        if (isMyRef(cm))
            pmu.token_in.datain(input_fifos[rg_token_in_idx].first);
    endrule

    // Token_in: consume on accept
    rule consume_token_in (configured == CONFIGURED &&& !reconfiguring
                           &&& input_fifos[rg_token_in_idx].notEmpty
                           &&& pmu.token_in.accept
                           &&& rg_token_in_idx != rg_data_in_idx);
        ChannelMessage cm = unpack(input_fifos[rg_token_in_idx].first);
        if (isMyRef(cm) && isDealloc(cm)) begin
            rank_count[1] <= rank_count[1] - 1;
            $display("For sid: %d, pid: %d, decrementing rank_count[1] to %d", fromMaybe(?, my_id).sid.id, fromMaybe(?, my_id).pid, rank_count[1] - 1);
        end
        input_fifos[rg_token_in_idx].deq;
    endrule

    // ================================================================
    // Data_out: forward from PMU to output
    // ================================================================
    rule drive_data_out (configured == CONFIGURED &&& !reconfiguring
                         &&& pmu.data_out.dataout matches tagged Valid .bits
                         &&& output_fifos[rg_data_out_idx].notFull
                         &&& rg_data_out_idx != rg_token_out_idx
                         );
        ChannelMessage cm = unpack(bits);
        if (isValid(my_id)) begin
            cm.id = fromMaybe(?, my_id);
            if (cm.body matches tagged Tag_Inner {.d, .st, .ic, .et})
                cm.body = tagged Tag_Inner tuple4(d, st, my_stage + 1, et);
        end
        output_fifos[rg_data_out_idx].enq(pack(cm));
        pmu.data_out.ack;
    endrule

    // ================================================================
    // Token_out: forward from PMU to output
    // ================================================================
    rule drive_token_out (configured == CONFIGURED &&& !reconfiguring
                          &&& pmu.token_out.dataout matches tagged Valid .bits
                          &&& output_fifos[rg_token_out_idx].notFull
                          &&& rg_data_out_idx != rg_token_out_idx);
        ChannelMessage cm = unpack(bits);
        if (isValid(my_id)) begin
            cm.id = fromMaybe(?, my_id);
            if (cm.body matches tagged Tag_Inner {.d, .st, .ic, .et})
                cm.body = tagged Tag_Inner tuple4(d, st, my_stage + 1, et);
        end
        output_fifos[rg_token_out_idx].enq(pack(cm));
        pmu.token_out.ack;
    endrule

    // ================================================================
    // Passthrough non-PMU messages
    // ================================================================
    for (Integer i = 0; i < valueOf(NUM_INPUTS); i = i + 1) begin
        (* preempts = "consume_data_in, passthrough_port" *)
        (* preempts = "consume_token_in, passthrough_port" *)
        rule passthrough_port (input_fifos[i].notEmpty &&& output_fifos[i].notFull &&& !reconfiguring);
            ChannelMessage cm = unpack(input_fifos[i].first);
            Bool is_my_data_in  = (fromInteger(i) == rg_data_in_idx  && isMyInner(cm));
            Bool is_my_token_in = (fromInteger(i) == rg_token_in_idx && isMyInner(cm));

            if (!is_my_data_in && !is_my_token_in) begin
                if (isMyInner(cm)) begin
                    if (cm.body matches tagged Tag_Inner {.d, .st, .ic, .et}) begin
                        ChannelMessage out_cm = cm;
                        out_cm.body = tagged Tag_Inner tuple4(d, st, ic + 1, et);
                        output_fifos[i].enq(pack(out_cm));
                    end else
                        output_fifos[i].enq(input_fifos[i].first);
                end else
                    output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
            end
        endrule
    end

    // ================================================================
    // Configuration methods
    // ================================================================
    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) new_cfg);
        reconfiguring.send();
        Maybe#(ReconfigurableMemoryUnitState) state = tagged Invalid;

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

                    PMUSavedState pmu_st <- pmu.reconfigure(unpack(extend(pack(buff.rank))));

                    BufferizeState paused_st = BufferizeState {
                        rank_count: rank_count[0],
                        pmu_state: pmu_st
                    };

                    rank_count[0] <= 0;
                    state = tagged Valid (tagged Tag_Bufferize paused_st);
                    configured <= SELECTED_BUT_NOT_CONFIGURED;
                end
            endcase
        end else
            configured <= NOT_SELECTED;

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
