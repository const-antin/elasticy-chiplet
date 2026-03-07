import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import FIFO::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_TILEDRETILESTREAMIFY
`define DEBUG_TILEDRETILESTREAMIFY_DISPLAY(args) $display args
`else
`define DEBUG_TILEDRETILESTREAMIFY_DISPLAY(args) if (False) $display args
`endif

typedef 4 TILED_RETILE_STREAMIFY_NUM_INPUTS;
typedef 4 TILED_RETILE_STREAMIFY_NUM_OUTPUTS;

// TiledRetileStreamify
interface TiledRetileStreamify_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
endinterface

(* synthesize *)
module mkTiledRetileStreamify#(
    Bit#(4) stage_position
    ) (TiledRetileStreamify_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(Bool) filter_mask <- mkRegU;
    Reg#(Bool) split_row <- mkRegU;
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Reg#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) col_idx[2] <- mkCReg(2, 0);

    PulseWire output_used <- mkPulseWireOR;
    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);
    Wire#(Maybe#(UInt#(TAdd#(TLog#(TILE_SIZE), 1)))) next_col_idx <- mkDWire(tagged Invalid);

    rule compute if (configured == CONFIGURED && !reconfiguring);
        // Handle input for selected slot
        if (input_message.body matches tagged Tag_Inner .inner_tuple &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Tile .in_tile) begin
                StopToken out_st = st;
                if (end_token == 1) begin 
                    next_col_idx <= tagged Valid 0;
                end else if (st >= 2) begin 
                    next_col_idx <= tagged Valid 0;
                    // out_st stays the same - this does not have to be promoted, since marker already says "this is end of tile"
                end else if (st == 1) begin
                    next_col_idx <= tagged Valid ((col_idx[1] + 1) % fromInteger(valueOf(TILE_SIZE)));
                    out_st = st + 1; // promote a row to a tile
                end else begin 
                    next_col_idx <= tagged Valid col_idx[1];
                end 

                let scalar_sz = fromInteger(valueOf(SizeOf#(Scalar)));
                UInt#(32) bits_hi = (extend(col_idx[1]) + 1) * scalar_sz - 1;
                UInt#(32) bits_lo = bits_hi - (scalar_sz - 1);
                Tile row = in_tile[bits_hi : bits_lo];
                
                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile row, out_st, inner_count + 1, end_token),
                    id: input_message.id
                };
            end
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RetileStreamify .x) begin 
            filter_mask <= x.filter_mask; split_row <= x.split_row;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin 
            state = tagged Valid tagged Tag_RetileStreamify TiledRetileStreamifyState {col_idx: col_idx[0]};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        if (state matches tagged Tag_RetileStreamify .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            col_idx[0] <= s.col_idx;
            configured <= CONFIGURED;
        end 
        reconfiguring.send();
    endmethod

    method Action set_default_config();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            col_idx[0] <= 0;
            configured <= CONFIGURED;
        end
        reconfiguring.send();
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod

    interface SendCommit send;
        method Action ack();
            if (next_col_idx matches tagged Valid .v) begin
                col_idx[1] <= v;
                output_used.send();
                activityWire <= True;
            end else begin 
                `DEBUG_TILEDRETILESTREAMIFY_DISPLAY(("FATAL: Next col idx is invalid, but it should not be"));
            end 
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, compute_output);
        endmethod
    endinterface

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return output_used;
        endmethod
    endinterface
endmodule