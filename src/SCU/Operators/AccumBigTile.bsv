
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import Configs::*;
import CommitIfc::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_ACCUMBIGTILE
`define DEBUG_ACCUMBIGTILE_DISPLAY(args) $display args
`else
`define DEBUG_ACCUMBIGTILE_DISPLAY(args) if (False) $display args
`endif

interface AccumBigTile_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_from_ext;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_to_ext;
    interface RecvCommit#(ChannelMessageBits) recv_from_pmu;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_to_pmu;

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

module mkAccumBigTile#(
    // Interface to ALU
    function Tile compute_binary(Tile x, Tile y, Opcode opc),
    Bit#(4) stage_position
    ) (AccumBigTile_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(StopToken) rank <- mkReg(0);
    
    Reg#(Opcode) opc <- mkReg(ADD_BF16);

    Reg#(AccumBigTileState) state <- mkReg(AccumBigTile_Fill);
    Wire#(AccumBigTileState) next_state <- mkWire;

    Wire#(Bool) activity_internal <- mkDWire(False);
    Wire#(Bool) activity_to_pmu <- mkDWire(False);
    Wire#(Bool) activity_to_ext <- mkDWire(False);
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(Maybe#(ChannelMessage)) input_from_ext <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) input_from_pmu <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_to_ext <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_to_pmu <- mkDWire(tagged Invalid);

    Wire#(Bool) input_from_ext_used <- mkDWire(False);
    Wire#(Bool) input_from_pmu_used_a <- mkDWire(False);
    Wire#(Bool) input_from_pmu_used_b <- mkDWire(False);

    rule compute if (configured == CONFIGURED && !reconfiguring);
        if (input_from_ext matches tagged Valid .cur &&& cur.body matches tagged Tag_Inner .inner_tuple &&& state == AccumBigTile_Fill) begin 
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (st >= rank) begin
                next_state <= AccumBigTile_Drain;
            end else if (st == 2) begin 
                next_state <= AccumBigTile_Accum;
            end
            activity_internal <= True;

            // `DEBUG_ACCUMBIGTILE_DISPLAY(("Forwarding to PMU: ", fshow(ChannelMessage {body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token), id: cur.id})));
            output_to_pmu <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token), id: cur.id};
        end // accumulate 
        else if (
            input_from_ext matches tagged Valid .cur &&& cur.body matches tagged Tag_Inner .cur_inner &&&
            input_from_pmu matches tagged Valid .acc &&& acc.body matches tagged Tag_Inner .acc_inner &&& 
            state == AccumBigTile_Accum) begin 
            let out = compute_binary(tpl_1(cur_inner).Tag_Tile, tpl_1(acc_inner).Tag_Tile, opc);

            let st = tpl_2(cur_inner);
            if (st >= rank) begin
                next_state <= AccumBigTile_Drain;
            end

<<<<<<< HEAD
            // `DEBUG_ACCUMBIGTILE_DISPLAY(("Input 1: ", fshow(tpl_1(cur_inner))));
            // `DEBUG_ACCUMBIGTILE_DISPLAY(("Input 2: ", fshow(tpl_1(acc_inner))));
            // `DEBUG_ACCUMBIGTILE_DISPLAY(("Accumulating: ", fshow(ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile out, st, tpl_3(cur_inner) + 1, tpl_4(cur_inner)), id: cur.id})));
=======
            `DEBUG_ACCUMBIGTILE_DISPLAY(("Input 1: ", fshow(tpl_1(cur_inner))));
            `DEBUG_ACCUMBIGTILE_DISPLAY(("Input 2: ", fshow(tpl_1(acc_inner))));
            `DEBUG_ACCUMBIGTILE_DISPLAY(("Accumulating: ", fshow(ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile out, st, tpl_3(cur_inner) + 1, tpl_4(cur_inner)), id: cur.id})));
>>>>>>> remotes/origin/scheduler-opt
            output_to_pmu <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile out, st, tpl_3(cur_inner) + 1, tpl_4(cur_inner)), id: cur.id};
        end // drain
        else if (
            input_from_pmu matches tagged Valid .cur &&& cur.body matches tagged Tag_Inner .cur_inner &&&
            state == AccumBigTile_Drain) begin 
            let {inner_data, st, inner_count, end_token} = cur_inner;

            StopToken out_st;
            if (st >= rank) begin
                out_st = st - rank + 2;
            end else begin 
                out_st = st;
            end

            if (st >= rank) begin  
                next_state <= AccumBigTile_Fill;
            end

            // `DEBUG_ACCUMBIGTILE_DISPLAY(("Draining: ", fshow(ChannelMessage {body: tagged Tag_Inner tuple4(inner_data, out_st, inner_count + 1, end_token), id: cur.id})));
            output_to_ext <= tagged Valid ChannelMessage {body: tagged Tag_Inner tuple4(inner_data, out_st, inner_count + 1, end_token), id: cur.id};
        end
    endrule

    rule set_activity if (activity_internal || activity_to_pmu || activity_to_ext);
        activityWire <= True;
    endrule

    rule update_state if (input_from_ext_used || input_from_pmu_used_a || input_from_pmu_used_b);
        state <= next_state;
    endrule
    
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AccumBigTile .x) begin 
            rank <= x.rank; opc <= x.opc;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end

        Maybe#(ReconfigurableComputeUnitState) st = tagged Invalid;
        if (prev_configured == CONFIGURED) begin 
            st = tagged Valid tagged Tag_AccumBigTile state;
        end
        return st;
    endmethod
    
    method Action set_state(ReconfigurableComputeUnitState st);
        reconfiguring.send();
        if (st matches tagged Tag_AccumBigTile .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            state <= s;
            configured <= CONFIGURED;
        end 
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            state <= AccumBigTile_Fill;
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod

    interface RecvCommit recv_from_ext;
        method Action datain(ChannelMessageBits msg_bits);
            input_from_ext <= tagged Valid unpack(msg_bits);
        endmethod

        method Bool accept();
            return input_from_ext_used;
        endmethod
    endinterface
    
    interface SendCommit send_to_ext;
        method Action ack();
            if (output_to_ext matches tagged Valid .msg) begin
                input_from_pmu_used_a <= True;
                activity_to_ext <= True;
            end 
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_to_ext);
        endmethod
    endinterface
    
    interface RecvCommit recv_from_pmu;
        method Action datain(ChannelMessageBits msg_bits);
            input_from_pmu <= tagged Valid unpack(msg_bits);
        endmethod

        method Bool accept();
            return input_from_pmu_used_a || input_from_pmu_used_b;
        endmethod
    endinterface
    
    interface SendCommit send_to_pmu;
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_to_pmu);
        endmethod

        method Action ack();
            if (output_to_pmu matches tagged Valid .msg) begin
                if (state == AccumBigTile_Fill) begin 
                    input_from_ext_used <= True;
                end else if (state == AccumBigTile_Accum) begin
                    input_from_pmu_used_b <= True;
                    input_from_ext_used <= True;
                end
                activity_to_pmu <= True;
            end 
        endmethod
    endinterface
endmodule