import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_PARALLELSYNC 0
`define DEBUG_PARALLELSYNC_DISPLAY(args) (`DEBUG_PARALLELSYNC != 0 ? $display args : noAction)

interface ParallelSync_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_a;
    interface RecvCommit#(ChannelMessageBits) recv_b;
    interface Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkParallelSync#(
    Bit#(4) stage_position
    ) (ParallelSync_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked_a[2] <- mkCReg(2, True);
    Reg#(Bool) rg_outputs_end_token_acked_b[2] <- mkCReg(2, True);


    Wire#(ChannelMessage) input_a_message <- mkWire;
    Wire#(ChannelMessage) input_b_message <- mkWire;
    Vector#(2, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(2, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    Vector#(2, Reg#(Bool)) dequeued <- replicateM(mkConfigReg(False));
    Wire#(Bool) accept_wire <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&&
                    input_a_message.body matches tagged Tag_Data .a_tuple &&&
                    input_b_message.body matches tagged Tag_Data .b_tuple);
        let a_data = tpl_1(a_tuple); let a_st = tpl_2(a_tuple); let a_t_st = tpl_3(a_tuple);
        let b_data = tpl_1(b_tuple); let b_st = tpl_2(b_tuple); let b_t_st = tpl_3(b_tuple);
        // Each lane forwards its own t_st (dfsim parallel_sync.rs).
        output_messages[0] <= tagged Valid ChannelMessage {
            body: tagged Tag_Data tuple3(a_data, b_st, a_t_st),
            id: input_a_message.id
        };
        output_messages[1] <= tagged Valid ChannelMessage {
            body: tagged Tag_Data tuple3(b_data, b_st, b_t_st),
            id: input_b_message.id
        };
    endrule

    // dfsim parallel_sync.rs requires both lanes to deliver Message::End in
    // the same lockstep step (it panics on desync otherwise); once both do,
    // it broadcasts Message::End to both outputs and terminates. This rule
    // re-fires every cycle both inputs keep presenting Tag_EndToken (they're
    // plain Wires upstream must keep re-driving until accepted), so the
    // Tag_EndToken pair stays held stable on both outputs until accept_rule
    // observes both have been dequeued -- the same persistent-state pattern
    // `compute`/`accept_rule` already use for ordinary data, not a one-shot
    // pulse that a DWire would drop under backpressure.
    rule compute_end if (!reconfiguring &&& configured == CONFIGURED &&&
                        input_a_message.body matches tagged Tag_EndToken &&&
                        input_b_message.body matches tagged Tag_EndToken);
        output_messages[0] <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: input_a_message.id
        };
        output_messages[1] <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: input_b_message.id
        };
    endrule

    (* no_implicit_conditions *)
    rule accept_rule if (!reconfiguring &&& configured == CONFIGURED);
        Bool all_dequeued = True;
        for (Integer i = 0; i < 2; i = i + 1) begin
            all_dequeued = all_dequeued && (new_dequeued[i] || dequeued[i]);
        end
        accept_wire <= all_dequeued;
        if (all_dequeued) begin
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
        end else begin
            for (Integer i = 0; i < 2; i = i + 1) begin
                dequeued[i] <= new_dequeued[i] || dequeued[i];
            end
        end
    endrule

    Vector#(2, PulseWire) outputs_end_token_acked <- replicateM(mkPulseWire);

    rule do_end_ack_a if (outputs_end_token_acked[0]);
        rg_outputs_end_token_acked_a[1] <= True;
    endrule 

    rule do_end_ack_b if (outputs_end_token_acked[1]);
        rg_outputs_end_token_acked_b[1] <= True;
    endrule 

    function SendCommit#(Maybe#(ChannelMessageBits)) mkSendInterface(Integer i);
        return (interface SendCommit;
            method Action ack();
                if (maybe_channel_inner_stream_end(output_messages[i])) outputs_end_token_acked[i].send();
                new_dequeued[i] <= True;
            endmethod

            method Maybe#(ChannelMessageBits) dataout();
                Maybe#(ChannelMessage) r = tagged Invalid;
                if (!dequeued[i]) begin
                    r = output_messages[i];
                end
                return fmap(pack, r);
            endmethod
        endinterface);
    endfunction

    interface RecvCommit recv_a;
        method Action datain(ChannelMessageBits msg_bits);
            input_a_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    interface RecvCommit recv_b;
        method Action datain(ChannelMessageBits msg_bits);
            input_b_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    interface send = genWith(mkSendInterface);

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_ParallelSync .x) begin
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked_a[0] <= False;
            rg_outputs_end_token_acked_b[0] <= False;
        end else begin
            rg_outputs_end_token_acked_a[0] <= True;
            rg_outputs_end_token_acked_b[0] <= True;
        end
        configured <= next_configured;
    endmethod



    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked_a[1] && rg_outputs_end_token_acked_b[1];
    endmethod
endmodule
