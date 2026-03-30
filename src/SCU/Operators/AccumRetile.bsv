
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
`ifdef DEBUG_ACCUMRETILE
`define DEBUG_ACCUMRETILE_DISPLAY(args) $display args
`else
`define DEBUG_ACCUMRETILE_DISPLAY(args) if (False) $display args
`endif

typedef 4 ACCUM_RETILE_NUM_INPUTS;
typedef 4 ACCUM_RETILE_NUM_OUTPUTS;

// Definition of the actual meta-units 
interface AccumRetile_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

// Accum-Retile
(* synthesize *)
// Allow the consumer to sample `send.dataout` and fire `send.ack` in the same
// rule (common pattern in `ReconfigurableMetaUnit.enqueue_outputs`).
(* conflict_free = "send_ack, send_dataout" *)
module mkAccumRetile#(
    Bit#(4) stage_position
    ) (AccumRetile_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    
    Reg#(StopToken) rank <- mkRegU;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(Tile) acc <- mkReg(0);
    Wire#(Tile) next_acc <- mkWire;

    Reg#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) col_ptr <- mkReg(0);
    Wire#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) next_col_ptr <- mkWire;

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    PulseWire dequeued <- mkPulseWireOR;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    rule compute if (
        !reconfiguring &&& 
        configured == CONFIGURED &&& 
        input_message.body matches tagged Tag_Inner .inner_tuple
    );
        let {inner_data, st, inner_count, end_token} = inner_tuple;
        if (inner_data matches tagged Tag_Tile .tile) begin
            let shift = (valueOf(SizeOf#(Scalar)) * valueOf(TILE_SIZE));
            let novel = tile << (fromInteger(shift) * col_ptr);
            let newtile = acc | novel;

            Bool is_last = (col_ptr + 1 == fromInteger(valueOf(TILE_SIZE))) || (st >= rank);

            if (is_last) begin
                let out_rank = st - rank;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile newtile, out_rank, inner_count + 1, end_token),
                    id: input_message.id
                };
                next_col_ptr <= 0;
                next_acc <= 0;
            end else begin
                next_col_ptr <= col_ptr + 1;
                next_acc <= newtile;
                dequeued.send();
            end
        end
    endrule

    rule update_acc if (dequeued);
        acc <= next_acc;
        col_ptr <= next_col_ptr;
    endrule

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            dequeued.send();
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued;
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AccumRetile .x) begin 
            rank <= x.rank;
            acc <= 0;
            col_ptr <= 0;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin 
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end 
    endmethod
    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
