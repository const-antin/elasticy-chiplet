import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_PARALLELHELPER 0
`define DEBUG_PARALLELHELPER_DISPLAY(args) (`DEBUG_PARALLELHELPER != 0 ? $display args : noAction)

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
    // Latches per-port ack of a broadcast Tag_EndToken across cycles, since the
    // two downstream consumers may accept it on different cycles (mirrors
    // Broadcast.bsv's multi-recipient `dequeued` tracking).
    Vector#(2, Reg#(Bool)) end_port_dequeued <- replicateM(mkConfigReg(False));

    Wire#(ChannelMessage) input_message <- mkWire;
    Vector#(2, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(2, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    // Derived from `input_message` inside a guarded rule so the (always-ready)
    // `accept()` value method never has to read the raw input wire directly.
    Wire#(Bool) w_is_end <- mkDWire(False);

    // dfsim parallel_helper.rs: ordinary data alternates between out_a/out_b
    // via `flip`; on Message::End, broadcast End to BOTH outputs unconditionally
    // (not routed through `flip`). Kept as one rule (rather than two rules each
    // writing output_messages) so the mutually-exclusive Tag_Data/Tag_EndToken
    // branches don't look like a genuine scheduling conflict to the compiler.
    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_message.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple); let st = tpl_2(inner_tuple); let t_st = tpl_3(inner_tuple);
            let out_msg = tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(data, st, t_st),
                id: input_message.id
            };
            if (flip) begin
                output_messages[0] <= out_msg;
            end else begin
                output_messages[1] <= out_msg;
            end
        end else if (input_message.body matches tagged Tag_EndToken) begin
            w_is_end <= True;
            ChannelMessage end_msg = ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_message.id
            };
            output_messages[0] <= tagged Valid end_msg;
            output_messages[1] <= tagged Valid end_msg;
        end
    endrule

    (* no_implicit_conditions *)
    rule handle_ack if (!reconfiguring &&& configured == CONFIGURED);
        if (new_dequeued[0] || new_dequeued[1]) begin
            flip <= !flip;
        end
    endrule

    rule track_end_ack if (!reconfiguring &&& configured == CONFIGURED &&& w_is_end);
        Bool acc0 = new_dequeued[0] || end_port_dequeued[0];
        Bool acc1 = new_dequeued[1] || end_port_dequeued[1];
        if (acc0 && acc1) begin
            end_port_dequeued[0] <= False;
            end_port_dequeued[1] <= False;
        end else begin
            end_port_dequeued[0] <= acc0;
            end_port_dequeued[1] <= acc1;
        end
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            if (w_is_end)
                return (new_dequeued[0] || end_port_dequeued[0]) && (new_dequeued[1] || end_port_dequeued[1]);
            else
                return new_dequeued[0] || new_dequeued[1];
        endmethod
    endinterface

    method Vector#(2, SendCommit#(Maybe#(ChannelMessageBits))) send();
        function SendCommit#(Maybe#(ChannelMessageBits)) mkSendInterface(Integer i);
            return (interface SendCommit;
                method Action ack();
                    if (maybe_channel_inner_stream_end(output_messages[i])) begin
                        rg_output_end_acked[i] <= True;
                    end
                    new_dequeued[i] <= True;
                endmethod

                method Maybe#(ChannelMessageBits) dataout();
                    // Once this port has already consumed its copy of a
                    // broadcast End (end_port_dequeued[i]), stop offering it
                    // again while the sibling port is still catching up --
                    // `compute` keeps re-driving output_messages[i] every
                    // cycle the End is still in flight, and without this
                    // gate an already-acked port would see (and could
                    // re-consume) a duplicate End on every subsequent cycle.
                    if (end_port_dequeued[i])
                        return tagged Invalid;
                    else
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
            end_port_dequeued[0] <= False;
            end_port_dequeued[1] <= False;
        end else begin
            rg_output_end_acked[0] <= True;
            rg_output_end_acked[1] <= True;
            end_port_dequeued[0] <= False;
            end_port_dequeued[1] <= False;
        end
        configured <= next_configured;
    endmethod



    method Bool all_outputs_end_token_dequeued();
        return rg_output_end_acked[0] && rg_output_end_acked[1];
    endmethod
endmodule
