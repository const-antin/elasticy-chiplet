import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

// (no debug flags used; DebugFlags.bsv include removed -- CHECKLIST [T12])
`ifdef DEBUG_REPEATREF
    `define DEBUG_REPEATREF(args) $display args
`else
    `define DEBUG_REPEATREF(args) if (False) $display args
`endif

typedef 4 REPEAT_REF_INPUTS;
typedef 4 REPEAT_REF_OUTPUTS;

// RepeatRef
interface RepeatRef_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv_data;
    interface RecvCommit#(ChannelMessageBits) recv_ref;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
(* conflict_free = "set_new_config, send_ack" *)
module mkRepeatRef#(
    Bit#(4) stage_position
    ) (RepeatRef_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;
    
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(StopToken) rank <- mkReg(0);
    
    Wire#(ChannelMessage) input_data_message <- mkWire;
    Wire#(ChannelMessage) input_ref_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    Wire#(Bool) may_dequeue_data <- mkDWire(False);
    Wire#(Bool) may_dequeue_ref <- mkDWire(False);
    Wire#(Bool) go_dequeue_ref <- mkDWire(False);
    Wire#(Bool) go_dequeue_data <- mkDWire(False);

    // [0]=data stream ended, [1]=ref stream ended. dfsim repeat_ref.rs
    // triggers end-handling on EITHER stream's Message::End (not requiring
    // both simultaneously), then drains whichever side hasn't ended yet,
    // discarding any further messages on it, until it too delivers End.
    Reg#(Vector#(2, Bool)) rg_input_end_token_recv <- mkReg(replicate(False));
    // Both sides have ended: holding the terminal Tag_EndToken stable on
    // the output every cycle until SendCommit.ack() actually consumes it.
    Reg#(Bool) rg_ending <- mkReg(False);
    Reg#(GlobalPortID) rg_final_id <- mkRegU;
    // Clear-on-ack path: `emit_final_end` proposes clearing this every
    // cycle it fires, but only `send.ack()` (the actual consumer) commits
    // it, so backpressure re-offers the same terminal token while genuine
    // consumption stops it instead of resending forever.
    RWire#(Bool) next_ending <- mkRWire();

    function Bool isEndToken(ChannelMessageBody b) =
        case (b) matches
            tagged Tag_EndToken : True;
            default             : False;
        endcase;

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& !rg_ending);
        // Handle input for selected slot
        if (!rg_input_end_token_recv[0] &&& !rg_input_end_token_recv[1] &&&
            input_data_message.body matches tagged Tag_Data .data_tuple &&&
            input_ref_message.body matches tagged Tag_Data .ref_tuple) begin
            let data = tpl_1(data_tuple);
            let st = tpl_2(data_tuple);
            let t_st = tpl_3(data_tuple);
            let ref_data = tpl_1(ref_tuple);
            let ref_st = tpl_2(ref_tuple);
            let ref_t_st = tpl_3(ref_tuple);

            Data to_send = data;

            if (ref_st == rank) begin
                if (data matches tagged Tag_Ref .r) begin
                    to_send = tagged Tag_Ref tuple2(tpl_1(r), False);
                end
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(to_send, 0, t_st),
                    id: input_data_message.id
                };
                may_dequeue_ref <= True;
            end else if (ref_st > rank) begin
                // if (ref_st != st + 1 + rank) begin
                //     $display("FATAL: RepeatRef: mismatch between input stop count %d and reference stop count %d", st + 1, ref_st);
                //     $fatal(-1);
                // end else
                begin
                    if (data matches tagged Tag_Ref .r) begin
                        to_send = tagged Tag_Ref tuple2(tpl_1(r), True);
                    end
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Data tuple3(to_send, st + 1, t_st),
                        id: input_data_message.id
                    };
                    may_dequeue_data <= True;
                    may_dequeue_ref <= True;
                end
            end else begin
                // $display("Dropping repeatRef message of rank %d", ref_st);
                go_dequeue_ref <= True;
            end
        end else begin
            // End-of-stream transition: drain whichever side hasn't ended
            // yet independently (dfsim: either side's End starts draining
            // the other, discarding any remaining messages on it, rather
            // than requiring both to show End on the same cycle -- which
            // would deadlock whenever the two streams' Ends land on
            // different cycles).
            Vector#(2, Bool) next_ended = rg_input_end_token_recv;
            if (!rg_input_end_token_recv[0]) begin
                // Accept/dequeue whatever data presents this cycle, whether
                // it's a stale message to discard or the trailing End
                // itself -- either way the channel needs it consumed.
                go_dequeue_data <= True;
                if (isEndToken(input_data_message.body)) next_ended[0] = True;
            end
            if (!rg_input_end_token_recv[1]) begin
                go_dequeue_ref <= True;
                if (isEndToken(input_ref_message.body)) next_ended[1] = True;
            end
            rg_input_end_token_recv <= next_ended;
            if (next_ended[0] && next_ended[1]) begin
                rg_ending <= True;
                rg_final_id <= input_data_message.id;
            end
        end
    endrule

    rule emit_final_end if (!reconfiguring &&& configured == CONFIGURED &&& rg_ending);
        next_ending.wset(False);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: rg_final_id
        };
    endrule

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            dequeued <= True;
            if (next_ending.wget() matches tagged Valid .v) begin
                rg_ending <= v;
            end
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
            return (dequeued && may_dequeue_data) || go_dequeue_data;
        endmethod
    endinterface

    interface RecvCommit recv_ref;
        method Action datain(ChannelMessageBits msg_bits);
            input_ref_message <= unpack(msg_bits);
        endmethod

        method Bool accept();
            return dequeued && may_dequeue_ref || go_dequeue_ref;
        endmethod
    endinterface 

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RepeatRef .x) begin 
            next_configured = CONFIGURED;
            rank <= x.rank;
            rg_outputs_end_token_acked[0] <= False;
            rg_input_end_token_recv <= replicate(False);
            rg_ending <= False;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
            rg_input_end_token_recv <= replicate(False);
            rg_ending <= False;
        end
        configured <= next_configured;
    endmethod
    

    
    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule
