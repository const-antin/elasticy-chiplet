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
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessageBits) recv_data;
    interface RecvCommit#(ChannelMessageBits) recv_ref;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
endinterface

(* synthesize *)
module mkExpandRef#(
    Bit#(4) stage_position
    ) (ExpandRef_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(8)) expand_rank <- mkRegU;
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_data_message <- mkWire;
    Wire#(ChannelMessage) input_ref_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);

    Wire#(Bool) may_dequeue_data <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_data_message.body matches tagged Tag_Inner .data_tuple &&&
            input_ref_message.body matches tagged Tag_Inner .ref_tuple) begin
            let {inner_data, st_data, inner_count, et_data} = data_tuple;
            let {ref_data, st_ref, ref_inner_count, et_ref} = ref_tuple;

            StopToken expand_rank_st = unpack(resize(pack(expand_rank)));
            Bool consume_data = (st_ref >= expand_rank_st) || (et_ref > 0);

            Data out_data = inner_data;
            if (inner_data matches tagged Tag_Ref .r) begin
                out_data = tagged Tag_Ref tuple2(tpl_1(r), consume_data);
            end

            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(out_data, st_ref, inner_count + 1, et_ref),
                id: input_data_message.id
            };

            if (consume_data) begin
                may_dequeue_data <= True;
            end
        end
    endrule

    interface SendCommit send;
        method Action ack();
            dequeued <= True;
            activityWire <= True;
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

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ExpandRef .x) begin
            expand_rank <= x.rank;
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_ExpandRef ExpandRefState {};
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_ExpandRef .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule
