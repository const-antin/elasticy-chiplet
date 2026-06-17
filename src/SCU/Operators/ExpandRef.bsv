import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_EXPANDREF
    `define DEBUG_EXPANDREF_DISPLAY(args) $display args
`else
    `define DEBUG_EXPANDREF_DISPLAY(args) if (False) $display args
`endif

typedef 4 EXPAND_REF_INPUTS;
typedef 4 EXPAND_REF_OUTPUTS;

// ExpandRef
//
// Holds the current data element and repeats it for every element in the
// reference stream.  The output value comes from the data stream; the output
// stop structure comes from the reference stream.  The data element is consumed
// (advanced) only when the reference stream emits a stop token at or above
// expand_rank.

interface ExpandRef_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv_data;
    interface RecvCommit#(ChannelMessageBits) recv_ref;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkExpandRef#(
    Bit#(4) stage_position
    ) (ExpandRef_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(8)) expand_rank <- mkRegU;

    Wire#(ChannelMessage) input_data_message <- mkWire;
    Wire#(ChannelMessage) input_ref_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);

    Wire#(Bool) may_dequeue_data <- mkDWire(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_data_message.body matches tagged Tag_Inner .data_tuple &&&
            input_ref_message.body matches tagged Tag_Inner .ref_tuple) begin
            let {inner_data, st_data, et_data, t_st_data} = data_tuple;
            let {ref_data, st_ref, et_ref, t_st_ref} = ref_tuple;

            StopToken expand_rank_st = unpack(resize(pack(expand_rank)));
            Bool consume_data = (st_ref >= expand_rank_st) || (et_ref > 0);

            Data out_data = inner_data;
            if (inner_data matches tagged Tag_Ref .r) begin
                out_data = tagged Tag_Ref tuple2(tpl_1(r), consume_data);
            end

            // t_st comes from the data input (dfsim expand_ref.rs: td.t_st / r.t_st).
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(out_data, st_ref, et_ref, t_st_data),
                id: input_data_message.id
            };

            if (consume_data) begin
                may_dequeue_data <= True;
            end
        end
    endrule

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            dequeued <= True;
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    interface RecvCommit recv_data;
        method Action datain(ChannelMessageBits msg_bits);
            input_data_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued && may_dequeue_data;
        endmethod
    endinterface

    interface RecvCommit recv_ref;
        method Action datain(ChannelMessageBits msg_bits);
            input_ref_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued;
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ExpandRef .x) begin
            expand_rank <= unpack(extend(pack(x.rank)));
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule
