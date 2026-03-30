import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PARALLELHELPER `define DEBUG_PARALLELHELPER_DISPLAY(args) $display args `else `define DEBUG_PARALLELHELPER_DISPLAY(args) if (False) $display args `endif

interface ParallelHelper_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    method Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send();

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkParallelHelper#(
    Bit#(4) stage_position
    ) (ParallelHelper_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) flip <- mkConfigReg(True);
    Vector#(2, Reg#(Bool)) rg_output_end_acked <- replicateM(mkConfigReg(True));

    Wire#(ChannelMessage) input_message <- mkWire;
    Vector#(2, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(2, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            let out_msg = tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                id: input_message.id
            };
            if (flip) begin
                output_messages[0] <= out_msg;
            end else begin
                output_messages[1] <= out_msg;
            end
        end
    endrule

    (* no_implicit_conditions *)
    rule handle_ack if (!reconfiguring &&& configured == CONFIGURED);
        if (new_dequeued[0] || new_dequeued[1]) begin
            flip <= !flip;
        end
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return new_dequeued[0] || new_dequeued[1];
        endmethod
    endinterface

    method Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send();
        function SendCommit#(Maybe#(ChannelMessageBits)) mkSendInterface(Integer i);
            return (interface SendCommit;
                method Action ack();
                    if (maybe_channel_inner_stream_end(output_messages[i])) begin
                        rg_output_end_acked[0] <= True;
                        rg_output_end_acked[1] <= True;
                    end
                    new_dequeued[i] <= True;
                endmethod

                method Maybe#(ChannelMessageBits) dataout();
                    return fmap(pack, output_messages[i]);
                endmethod
            endinterface);
        endfunction

        Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send_vec = genWith(mkSendInterface);
        return send_vec;
    endmethod

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ParallelHelper .x) begin
            flip <= True;
            next_configured = CONFIGURED;
            rg_output_end_acked[0] <= False;
            rg_output_end_acked[1] <= False;
        end else begin
            rg_output_end_acked[0] <= True;
            rg_output_end_acked[1] <= True;
        end
        configured <= next_configured;
    endmethod



    method Bool all_outputs_end_token_dequeued();
        return rg_output_end_acked[0] && rg_output_end_acked[1];
    endmethod
endmodule
