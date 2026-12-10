import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_REPEATSTATIC 0
`define DEBUG_REPEATSTATIC_DISPLAY(args) (`DEBUG_REPEATSTATIC != 0 ? $display args : noAction)

typedef 4 REPEAT_STATIC_INPUTS;
typedef 4 REPEAT_STATIC_OUTPUTS;

// RepeatStatic
interface RepeatStatic_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
(* conflict_free = "set_new_config, send_ack" *)
module mkRepeatStatic#(
    Bit#(4) stage_position
    ) (RepeatStatic_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;
    
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(16)) num_repeats <- mkRegU;
    Reg#(Maybe#(UInt#(16))) count <- mkReg(tagged Invalid);
    Wire#(Maybe#(UInt#(16))) next_count <- mkDWire(tagged Invalid);
    
    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    // TEMP deadlock-debug: report stuck state (input-starved vs output-blocked).
    `ifndef SYNTHESIS
    Reg#(Bit#(32)) rs_dbg_cc <- mkReg(0);
    Wire#(Bool) w_input_is_inner <- mkDWire(False);
    Wire#(Bool) w_output_pending <- mkDWire(False);
    Wire#(Bool) w_output_is_end <- mkDWire(False);
    rule rs_dbg if (configured == CONFIGURED && !rg_outputs_end_token_acked[1]);
        rs_dbg_cc <= rs_dbg_cc + 1;
        if (rs_dbg_cc[11:0] == 0)
            $display("RS_DBG stage=%0d count_valid=%0d count=%0d num_repeats=%0d input_inner=%0d out_pending=%0d out_is_end=%0d dequeued=%0d",
                stage_position, isValid(count), fromMaybe(0, count), num_repeats,
                w_input_is_inner, w_output_pending, w_output_is_end, dequeued);
    endrule
    rule rs_dbg_probe;
        Bool ii = False;
        if (input_message.body matches tagged Tag_Data .*) ii = True;
        w_input_is_inner <= ii;
        w_output_pending <= isValid(output_message);
        w_output_is_end <= maybe_channel_inner_stream_end(output_message);
    endrule
    `endif

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& count matches tagged Valid .c);
        // count cycles 0..num_repeats-1 for every input tile (ack() wraps it
        // straight back to 0 rather than resting at num_repeats), so c==0 is
        // the only observable "expecting a fresh tile" state -- that's where
        // the input stream's End must be checked, mirroring dfsim's
        // `self.held.is_none()` gate (repeat_static.rs). Checking for
        // Tag_EndToken only in an unreachable c>=num_repeats branch (as
        // before) meant End could never be detected once num_repeats >= 1,
        // deadlocking forever on the last held tile.
        if (c == 0 &&& input_message.body matches tagged Tag_EndToken) begin
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_message.id
            };
        end else if (input_message.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple);
            let st = tpl_2(inner_tuple);
            let t_st = tpl_3(inner_tuple);
            Data to_send = data;
            StopToken out_st = st + 1;

            if (c == unpack(pack(num_repeats)) - 1) begin
                if (to_send matches tagged Tag_Ref .r) begin
                    to_send = tagged Tag_Ref tuple2(tpl_1(r), True);
                end
                out_st = st + 1;
            end else begin
                if (to_send matches tagged Tag_Ref .r) begin
                    to_send = tagged Tag_Ref tuple2(tpl_1(r), False);
                end
                out_st = 0;
            end

            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(to_send, out_st, t_st),
                id: input_message.id
            };
            next_count <= tagged Valid (c + 1);
        end
    endrule

    interface SendCommit send; 
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
                dequeued <= True;
            end else if (isValid(next_count) &&& next_count == tagged Valid num_repeats) begin
                count <= tagged Valid 0;
                dequeued <= True;
            end else if (isValid(next_count)) begin
                dequeued <= False;
                count <= next_count;
            end else begin
                dequeued <= False;
            end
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
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_RepeatStatic .x) begin 
            num_repeats <= x.num_repeats;
            count <= tagged Valid 0;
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
