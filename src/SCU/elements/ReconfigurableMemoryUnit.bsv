package ReconfigurableMemoryUnit;

import Vector::*;
import List::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import CPMUGrid::*;
import Configs::*;
import SpecialFIFOs::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLEMEMORYUNIT
`define DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(args) if (False) $display args
`endif

// -----------------------------------------------------------------------------
// Defaults (may be overridden by enclosing package)
typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

// -------------------- PMU Unit --------------------
interface MemoryUnit;
    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
    method Action set_state(Maybe#(ReconfigurableMemoryUnitState) st);
    method Action set_default_config();
    method Bool active();
endinterface

module mkMemoryUnit#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) input_fifos,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits))  output_fifos, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Int#(32) x, 
    Int#(32) y,
    Bit#(4) stage_position, 
    FIFOF#(ChannelMessageBits) neighbor_in,
    FIFOF#(ChannelMessageBits) neighbor_out
) (MemoryUnit);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    // State
    Reg#(Maybe#(StorageAddr)) stored_loc_paused <- mkReg(tagged Invalid);
    Reg#(Maybe#(StorageAddr)) loaded_loc_paused <- mkReg(tagged Invalid);
    Reg#(UInt#(32)) token_counter_paused <- mkReg(0);

    // avoid shadowing
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_data_in_idx     <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_token_in_idx    <- mkReg(1);
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_token_out_idx   <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_data_out_idx    <- mkReg(1);
    Reg#(Maybe#(StorageAddr)) rg_prev_location  <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Wire#(Bool) activityWire <- mkDWire(False);

    // Wires for PMU handling (no FIFO operations)
    Wire#(Bool) data_in_used <- mkDWire(False);
    Wire#(Bool) token_in_used <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) token_out_msg <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) data_out_msg <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) neighbor_out_msg <- mkDWire(tagged Invalid);
    
    // Separate activity wires for each operation type
    Wire#(Bool) pmu_activity <- mkDWire(False);
    Wire#(Bool) passthrough_activity <- mkDWire(False);

    Reg#(Bool) allocated <- mkReg(False);

    // Storage throttling
    Reg#(UInt#(32)) rank_count <- mkReg(0);
    Reg#(UInt#(32)) storage_limit <- mkReg(0);
    StopToken st_init = 0;
    Reg#(StopToken) rank <- mkReg(st_init);

    // NOTE: Do not index vectors with runtime Int#(32) here (illegal). When you
    // actually use the FIFOs, select via case/mux on the indices.

    rule handle_neighbor;
        // handle Neighbor input -> C grid NoC
        if (neighbor_in.notEmpty &&& c_grid_noc_can_put_ch(x, y)) begin
            ChannelMessage m = unpack(neighbor_in.first);
            if (m.body matches tagged Tag_NoC .p) begin
                c_grid_noc_put_ch(x, y, encodeNoCPayload(p));
                $display("neighbor_in_used at (%d, %d): ", x, y, fshow(m));
                neighbor_in.deq;
            end else begin
                let t = $finish(-1); // ERROR this shouldn't happen
            end
        end

        // Handle NEIGHBOR output <- C grid NoC
        if (c_grid_noc_can_get_ch(x, y) &&& neighbor_out.notFull) begin
            NocChBits bits <- c_grid_noc_get_ch(x, y);
            NoCPayload p = decodeNoCPayload(bits);

            GlobalPortID gid = isValid(my_id)
                ? my_id.Valid
                : GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
            let neighbor_outmsg = ChannelMessage { body: tagged Tag_NoC p, id: gid, ctr: 0 };
            neighbor_out_msg <= tagged Valid neighbor_outmsg;
            $display("neighbor_out_msg at (%d, %d): ", x, y, fshow(neighbor_outmsg));
            neighbor_out.enq(pack(neighbor_outmsg));
        end
    endrule 

    // ================== PMU HANDLING (wires only) ==================
    rule pmu_handle if (!reconfiguring &&& configured == CONFIGURED);
        $display("Running PMU_Handle for PMU at (%d, %d)", x, y);
        Bool any_pmu_activity = False;
        UInt#(32) rank_update = 0;
        
        $display("PMU Data In currently is: ", fshow(input_fifos[rg_data_in_idx].notEmpty));
        $display("Current rank_count is: ", rank_count);
        // Handle DATA input -> C grid
        if (c_grid_can_put(x, y, 0) &&& input_fifos[rg_data_in_idx].notEmpty &&& (rank_count < storage_limit)) begin
            ChannelMessage m = unpack(input_fifos[rg_data_in_idx].first);
            Bool should_process = False;
            case (m.body) matches
                tagged Tag_Inner .inner_tuple: begin
                    if (isValid(my_id) &&& m.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                        let {inner_data, st, inner_count, end_tok} = inner_tuple;
                        case (inner_data) matches
                            tagged Tag_Tile .t: begin
                                c_grid_put_bits(pack(x), pack(y), 0, 0, st, 0, 0, t);
                                should_process = True;
                                if (st >= rank) begin
                                    rank_update = rank_update + 1;
                                end
                            end
                        endcase
                    end
                end
                tagged Tag_Data .triple: begin
                    if (tpl_3(triple) == 1) begin
                        c_grid_put_bits(pack(x), pack(y), 0, 2, 0, 0, 0, 0);
                        should_process = True;
                    end
                end
                default: noAction; // ignore tokens on data_in
            endcase
            if (should_process) begin
                data_in_used <= True;
                any_pmu_activity = True;
                `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(("data_in_used: ", fshow(m)));
            end
        end

        // Handle TOKEN input -> C grid
        if (c_grid_can_put(x, y, 1) &&& input_fifos[rg_token_in_idx].notEmpty) begin
            `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(("token_in_seen: "));
            ChannelMessage m = unpack(input_fifos[rg_token_in_idx].first);
            Bool should_process = False;
            case (m.body) matches
                tagged Tag_Inner .inner_tuple: begin
                    `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(("token_in_seen 1.5: "));
                    if (isValid(my_id) &&& m.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                        `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(("token_in_seen 2: ", fshow(m)));
                        let {inner_data, st, inner_count, end_tok} = inner_tuple;
                        case (inner_data) matches
                            tagged Tag_Ref .r: begin
                                `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(("token_in_seen 3: ", fshow(m)));
                                c_grid_put_bits(pack(x), pack(y), 1, 1, st, tpl_1(r), (tpl_2(r) ? 1 : 0), 0);
                                should_process = True;
                                if (tpl_2(r)) begin
                                    rank_update = rank_update - 1;
                                end
                            end
                        endcase
                    end
                end
                tagged Tag_Data .triple: begin
                    if (tpl_3(triple) == 1) begin
                        c_grid_put_bits(pack(x), pack(y), 1, 2, 0, 0, 0, 0);
                        should_process = True;
                    end
                end
                default: noAction; // ignore data on token_in
            endcase
            if (should_process) begin
                token_in_used <= True;
                any_pmu_activity = True;
                `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(("token_in_used: ", fshow(m)));
            end
        end
        rank_count <= rank_count + rank_update;

        // Handle TOKEN output <- C grid
        if (c_grid_can_get(x, y, 0) &&& output_fifos[rg_token_out_idx].notFull) begin
            let w <- c_grid_get_bits(x, y, 0);
            let m = c2ch(truncate(w));                 // must be Msg_Token or Msg_End per C side
            // Set the message ID from my_id (c2ch doesn't preserve ID)
            if (isValid(my_id)) begin
                m.id = my_id.Valid;
            end
            // Wrap in Tag_Inner if it's Tag_Data and matches our stream ID
            if (isValid(my_id) &&& m.body matches tagged Tag_Data .triple) begin
                m.body = tagged Tag_Inner tuple4(tpl_1(triple), tpl_2(triple), unpack(zeroExtend(stage_position)) + 1, tpl_3(triple));
            end
            token_out_msg <= tagged Valid m;
            `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(("token_out_msg: ", fshow(m)));
            any_pmu_activity = True;
        end

        // Handle DATA output <- C grid
        if (c_grid_can_get(x, y, 1) &&& output_fifos[rg_data_out_idx].notFull) begin
            let w <- c_grid_get_bits(x, y, 1);
            let m = c2ch(truncate(w));                 // must be Msg_Data or Msg_End per C side
            // Set the message ID from my_id (c2ch doesn't preserve ID)
            if (isValid(my_id)) begin
                m.id = my_id.Valid;
            end
            // Wrap in Tag_Inner if it's Tag_Data and matches our stream ID
            if (isValid(my_id) &&& m.body matches tagged Tag_Data .triple) begin
                m.body = tagged Tag_Inner tuple4(tpl_1(triple), tpl_2(triple), unpack(zeroExtend(stage_position)) + 1, tpl_3(triple));
            end
            data_out_msg <= tagged Valid m;
            `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(("data_out_msg: ", fshow(m)));
            any_pmu_activity = True;
        end
        
        pmu_activity <= any_pmu_activity;
    endrule

    // ================== FIFO HANDLING (passthrough) ==================
    // (* no_implicit_conditions *)
    rule passthrough if (!reconfiguring);
        Bool any_passthrough_activity = False;
        
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_INPUTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            Bool cond3_val = False;
            Bool cond4_val = False;
            
            if (truncate(i) == rg_token_out_idx &&& isValid(token_out_msg) &&& configured == CONFIGURED) cond1_val = True;
            if (truncate(i) == rg_data_out_idx &&& isValid(data_out_msg) &&& configured == CONFIGURED) cond2_val = True;
            if (truncate(i) == rg_data_in_idx &&& data_in_used) cond3_val = True;
            if (truncate(i) == rg_token_in_idx &&& token_in_used) cond4_val = True;
            
            let combined_cond = cond1_val || cond2_val || cond3_val || cond4_val;
            ChannelMessage cm_i = unpack(input_fifos[i].first);
            
            // Priority 1: Tag_Inner for a different stage -- pass through on any port
            if (input_fifos[i].notEmpty &&& output_fifos[i].notFull &&&
                cm_i.body matches tagged Tag_Inner .inner_tuple &&&
                isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid &&&
                tpl_3(inner_tuple) != unpack(zeroExtend(stage_position))) begin
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
            // Priority 2: Tag_Inner for this stage on a non-PMU port -- increment and pass through
            end else if (input_fifos[i].notEmpty &&& output_fifos[i].notFull &&&
                cm_i.body matches tagged Tag_Inner .inner_tuple &&&
                isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid &&&
                tpl_3(inner_tuple) == unpack(zeroExtend(stage_position)) &&&
                truncate(i) != rg_token_out_idx &&&
                truncate(i) != rg_data_out_idx &&&
                truncate(i) != rg_data_in_idx &&&
                truncate(i) != rg_token_in_idx) begin
                let next_tuple = tuple4(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1, tpl_4(inner_tuple));
                let outmsg = ChannelMessage {
                    body: tagged Tag_Inner next_tuple,
                    id: cm_i.id,
                    ctr: cm_i.ctr
                };
                output_fifos[i].enq(pack(outmsg));
                input_fifos[i].deq;
            // Priority 3: PMU compute
            end else if (combined_cond) begin
                if (cond1_val &&& token_out_msg matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(pack(outmsg));
                end
                else if (cond2_val &&& data_out_msg matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(pack(outmsg));
                end
                if ((cond3_val || cond4_val) &&& input_fifos[i].notEmpty) begin
                    input_fifos[i].deq;
                end
            // Priority 4: Other passthrough
            end else if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin
                Bool is_stalled_pmu_input = False;
                if (configured == CONFIGURED &&&
                    (truncate(i) == rg_data_in_idx || truncate(i) == rg_token_in_idx) &&&
                    cm_i.body matches tagged Tag_Inner .inner_tuple &&&
                    isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid &&&
                    tpl_3(inner_tuple) == unpack(zeroExtend(stage_position)))
                    is_stalled_pmu_input = True;

                if (!is_stalled_pmu_input) begin
                    output_fifos[i].enq(input_fifos[i].first);
                    input_fifos[i].deq;
                    any_passthrough_activity = True;
                end
            end
        end
        
        passthrough_activity <= any_passthrough_activity;
    endrule

    // Combine all activity signals into a single wire
    (* no_implicit_conditions *)
    rule combine_activity;
        activityWire <= pmu_activity || passthrough_activity;
    endrule

    method ActionValue#(Maybe#(ReconfigurableMemoryUnitState)) set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) new_cfg);
        reconfiguring.send();
        let _unused = `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY(("set_new_config called for PMU at (%d, %d)", x, y));
        Maybe#(ReconfigurableMemoryUnitState) state = tagged Invalid;

        // If a valid config is provided, configure the PMU
        let next_configured = NOT_SELECTED;
        if (new_cfg matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Bufferize .buff: begin
                    c_grid_set_pmu_rank(y, x, unpack(extend(pack(buff.rank))));
                    rg_data_in_idx  <= buff.data_input_idx;
                    rg_token_in_idx <= buff.token_input_idx;
                    rg_token_out_idx<= buff.token_output_idx;
                    rg_data_out_idx <= buff.data_output_idx;
                    storage_limit <= buff.storage_limit;
                    rank <= buff.rank;
                    
                    // Capture current state after config
                    BufferizeState paused_st <- c_grid_pause(y, x);
                    rank_count <= paused_st.rank_count;
                    stored_loc_paused <= paused_st.stored_loc_paused;
                    loaded_loc_paused <= paused_st.loaded_loc_paused;
                    token_counter_paused <= paused_st.token_counter_paused;
                    state = tagged Valid (tagged Tag_Bufferize paused_st);
                    next_configured = SELECTED_BUT_NOT_CONFIGURED;
                end
            endcase
        end 

        configured <= next_configured;
        return state;
    endmethod

    method Action set_state(Maybe#(ReconfigurableMemoryUnitState) st);
        reconfiguring.send();
        if (st matches tagged Valid .state &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            case (state) matches
                tagged Tag_Bufferize .buff_state: begin
                    configured <= CONFIGURED;
                    // Resume with the provided state
                    Bit#(64) stored_bits = packStorageAddrMaybe(buff_state.stored_loc_paused);
                    Bit#(64) loaded_bits = packStorageAddrMaybe(buff_state.loaded_loc_paused);
                    c_grid_resume_bits(y, x, 
                                     truncate(stored_bits), truncate(stored_bits >> 32),
                                     truncate(loaded_bits), truncate(loaded_bits >> 32),
                                     pack(buff_state.token_counter_paused));
                    stored_loc_paused <= buff_state.stored_loc_paused;
                    loaded_loc_paused <= buff_state.loaded_loc_paused;
                    token_counter_paused <= buff_state.token_counter_paused;
                    rank_count <= buff_state.rank_count;
                    let _unused = `DEBUG_RECONFIGURABLEMEMORYUNIT_DISPLAY((
                        "PMU[%0d,%0d] Restored state via set_state: stored=", x, y,
                        fshow(buff_state.stored_loc_paused), " loaded=", fshow(buff_state.loaded_loc_paused),
                        " token_counter=", buff_state.token_counter_paused
                    ));
                end
            endcase
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            // Resume PMU using the paused snapshot captured in set_new_config.
            // (Leaving the C PMU "paused" can block internal progress and corrupt subsequent behavior.)
            c_grid_resume(y, x, stored_loc_paused, loaded_loc_paused, token_counter_paused);
            rank_count <= 0;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

endpackage

