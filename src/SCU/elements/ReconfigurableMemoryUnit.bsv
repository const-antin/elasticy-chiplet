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
import Operation::*;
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
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) input_fifos,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage))  output_fifos, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Int#(32) x, 
    Int#(32) y,
    Bit#(4) stage_position
) (MemoryUnit);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    // State
    Reg#(Maybe#(StorageAddr)) stored_loc_paused <- mkReg(tagged Invalid);
    Reg#(Maybe#(StorageAddr)) loaded_loc_paused <- mkReg(tagged Invalid);
    Reg#(UInt#(32)) token_counter_paused <- mkReg(0);

    // avoid shadowing
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_data_in_idx     <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_token_in_idx    <- mkReg(1);
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_neighbor_in_idx <- mkReg(2);
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_token_out_idx   <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_data_out_idx    <- mkReg(1);
    Reg#(UInt#(TLog#(NUM_PORTS)))   rg_neighbor_out_idx <- mkReg(2);
    Reg#(Maybe#(StorageAddr)) rg_prev_location  <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Wire#(Bool) activityWire <- mkDWire(False);

    // Wires for PMU handling (no FIFO operations)
    Wire#(Bool) data_in_used <- mkDWire(False);
    Wire#(Bool) token_in_used <- mkDWire(False);
    Wire#(Bool) neighbor_in_used <- mkDWire(False);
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

    // ================== PMU HANDLING (wires only) ==================
    rule pmu_handle if (!reconfiguring &&& configured == CONFIGURED);
        Bool any_pmu_activity = False;
        UInt#(32) rank_update = 0;
        
        // Handle DATA input -> C grid
        if (c_grid_can_put(x, y, 0) &&& input_fifos[rg_data_in_idx].notEmpty &&& (rank_count < storage_limit)) begin
            ChannelMessage m = input_fifos[rg_data_in_idx].first;
            Bool should_process = False;
            case (m.body) matches
                tagged Tag_Inner .inner_tuple: begin
                    if (isValid(my_id) &&& m.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                        let {inner_data, st, inner_count, end_tok} = inner_tuple;
                        case (inner_data) matches
                            tagged Tag_Tile .t: begin
                                c_grid_put_bits(pack(x), pack(y), 0, 0, st, 0, 0, t);
                                should_process = True;
                                if (st == rank) begin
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
            ChannelMessage m = input_fifos[rg_token_in_idx].first;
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

        // handle Neighbor input -> C grid NoC
        if (input_fifos[rg_neighbor_in_idx].notEmpty &&& c_grid_noc_can_put_ch(x, y)) begin
            ChannelMessage m = input_fifos[rg_neighbor_in_idx].first;
            // Just forward the channel message to the C PMU NoC
            c_grid_noc_put_ch(x, y, m);
            neighbor_in_used <= True;
            any_pmu_activity = True;
            $display("neighbor_in_used: ", fshow(m));
        end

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
        
        // Handle NEIGHBOR output <- C grid NoC
        if (c_grid_noc_can_get_ch(x, y) &&& output_fifos[rg_neighbor_out_idx].notFull) begin
            NocChBits bits <- c_grid_noc_get_ch(x, y);
            NoCPayload p = decodeNoCPayload(bits);

            // Build fully-initialized ChannelMessage for NoC routing
            GlobalPortID gid = isValid(my_id)
                ? my_id.Valid
                : GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
            let outmsg = ChannelMessage { body: tagged Tag_NoC p, id: gid, ctr: 0 };
            neighbor_out_msg <= tagged Valid outmsg;
            any_pmu_activity = True;
            $display("neighbor_out_msg: ", fshow(outmsg));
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
            Bool cond5_val = False;   // NEW: neighbor out
            Bool cond6_val = False;   // NEW: neighbor in
            
            // Check if this port should output PMU token
            if (truncate(i) == rg_token_out_idx &&& isValid(token_out_msg) &&& configured == CONFIGURED) cond1_val = True;
            // Check if this port should output PMU data
            if (truncate(i) == rg_data_out_idx &&& isValid(data_out_msg) &&& configured == CONFIGURED) cond2_val = True;
            // Check if this port should dequeue data input
            if (truncate(i) == rg_data_in_idx &&& data_in_used) cond3_val = True;
            // Check if this port should dequeue token input
            if (truncate(i) == rg_token_in_idx &&& token_in_used) cond4_val = True;
            // NEW: Check if this port should output PMU neighbor message
            if (truncate(i) == rg_neighbor_out_idx &&& isValid(neighbor_out_msg)) cond5_val = True;
            // NEW: neighbor input
            if (truncate(i) == rg_neighbor_in_idx  &&& neighbor_in_used)          cond6_val = True;
            
            let combined_cond = cond1_val || cond2_val || cond3_val || cond4_val || cond5_val || cond6_val;
            
            if (combined_cond) begin
                // Handle PMU outputs
                if (cond1_val &&& token_out_msg matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                else if (cond2_val &&& data_out_msg matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                else if (cond5_val &&& neighbor_out_msg matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                // Handle PMU input dequeues
                if ((cond3_val || cond4_val || cond6_val) &&& input_fifos[i].notEmpty) begin
                    input_fifos[i].deq;
                end
            end else if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin
                let inmsg = input_fifos[i].first;
                    // Handle Tag_Inner messages: increment inner_count if they match our stream ID
                if (inmsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inmsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    if (truncate(i) != rg_token_out_idx &&& 
                        truncate(i) != rg_data_out_idx &&& 
                        truncate(i) != rg_data_in_idx &&& 
                        truncate(i) != rg_token_in_idx &&& 
                        truncate(i) != rg_neighbor_in_idx &&&
                        truncate(i) != rg_neighbor_out_idx) begin
                        let next_tuple = tuple4(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1, tpl_4(inner_tuple));
                        let outmsg = ChannelMessage {
                            body: tagged Tag_Inner next_tuple,
                            id: inmsg.id,
                            ctr: inmsg.ctr
                        };
                        output_fifos[i].enq(outmsg);
                        input_fifos[i].deq;
                    end 
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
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
                    rg_neighbor_in_idx <= buff.neighbor_input_idx;
                    rg_neighbor_out_idx <= buff.neighbor_output_idx;
                    rg_token_out_idx<= buff.token_output_idx;
                    rg_data_out_idx <= buff.data_output_idx;
                    rg_prev_location  <= buff.prevLocation;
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

