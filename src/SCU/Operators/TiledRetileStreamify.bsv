import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import FIFO::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_TILEDRETILESTREAMIFY 0
`define DEBUG_TILEDRETILESTREAMIFY_DISPLAY(args) (`DEBUG_TILEDRETILESTREAMIFY != 0 ? $display args : noAction)

typedef 4 TILED_RETILE_STREAMIFY_NUM_INPUTS;
typedef 4 TILED_RETILE_STREAMIFY_NUM_OUTPUTS;

// TiledRetileStreamify
interface TiledRetileStreamify_IFC;
    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkTiledRetileStreamify#(
    Bit#(4) stage_position
    ) (TiledRetileStreamify_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(Bool) filter_mask <- mkRegU;
    Reg#(Bool) split_row <- mkRegU;
    
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    Reg#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) col_idx[2] <- mkCReg(2, 0);

    PulseWire output_used <- mkPulseWireOR;
    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);
    Wire#(Maybe#(UInt#(TAdd#(TLog#(TILE_SIZE), 1)))) next_col_idx <- mkDWire(tagged Invalid);

    rule compute if (configured == CONFIGURED && !reconfiguring);
        // Handle input for selected slot
        if (input_message.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple); let st = tpl_2(inner_tuple); let t_st = tpl_3(inner_tuple);
            if (data matches tagged Tag_Tile .in_tile) begin
                StopToken out_st = st;
                if (st >= 2) begin
                    next_col_idx <= tagged Valid 0;
                    // out_st stays the same - this does not have to be promoted, since marker already says "this is end of tile"
                end else if (st == 1) begin
                    next_col_idx <= tagged Valid ((col_idx[1] + 1) % fromInteger(valueOf(TILE_SIZE)));
                    out_st = st + 1; // promote a row to a tile
                end else begin
                    next_col_idx <= tagged Valid col_idx[1];
                end

                // Packed tiles use row-major scalar order. Return the selected
                // row or column as a vector packed into output row zero.
                Tile row = 0;
                for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) begin
                    UInt#(32) source = split_row ? zeroExtend(col_idx[1]) * fromInteger(valueOf(TILE_SIZE)) + fromInteger(i) :
                        fromInteger(i * valueOf(TILE_SIZE)) + zeroExtend(col_idx[1]);
                    Bit#(SizeOf#(Scalar)) scalar = truncate(in_tile >> (source * fromInteger(valueOf(SizeOf#(Scalar)))));
                    row = row | (zeroExtend(scalar) << (i * valueOf(SizeOf#(Scalar))));
                end

                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile row, out_st, t_st),
                    id: input_message.id
                };
            end
        end else if (input_message.body matches tagged Tag_EndToken) begin
            // dfsim tiled_retile_streamify.rs: forward Message::End
            // unchanged and reset the column counter. Re-derived every
            // cycle from the stable input_message wire (upstream keeps
            // re-presenting until accept() returns true), so the emitted
            // Tag_EndToken stays held on compute_output until genuinely
            // acked rather than being a one-shot, droppable write.
            next_col_idx <= tagged Valid 0;
            compute_output <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_message.id
            };
        end
    endrule

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RetileStreamify .x) begin 
            if (x.filter_mask) begin
                $display("ERROR TiledRetileStreamify filter_mask is unsupported");
                $finish(1);
            end
            filter_mask <= x.filter_mask; split_row <= x.split_row;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            col_idx[0] <= 0;
        end else begin 
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end 
    endmethod    

    interface SendCommit send;
        method Action ack();
            if (next_col_idx matches tagged Valid .v) begin
                col_idx[1] <= v;
                output_used.send();
            end else begin 
                `DEBUG_TILEDRETILESTREAMIFY_DISPLAY(("FATAL: Next col idx is invalid, but it should not be"));
            end 

            if (maybe_channel_inner_stream_end(compute_output)) begin
                rg_outputs_end_token_acked[1] <= True;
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

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
