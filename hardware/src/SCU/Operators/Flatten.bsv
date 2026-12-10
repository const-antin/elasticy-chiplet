import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_FLATTEN 0
`define DEBUG_FLATTEN_DISPLAY(args) (`DEBUG_FLATTEN != 0 ? $display args : noAction)

typedef 4 FLATTEN_NUM_INPUTS;
typedef 4 FLATTEN_NUM_OUTPUTS;

// Flatten
interface Flatten_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkFlatten#(
    Bit#(4) stage_position
    ) (Flatten_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(StopToken) rank <- mkReg(0);
        

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        let inmsg = input_message;
        if (inmsg.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple);
            let st = tpl_2(inner_tuple);
            let t_st = tpl_3(inner_tuple);

            StopToken out_st;
            if (st == rank) begin
                out_st = st - 1;
            end else if (st > rank) begin
                out_st = st - 1;
            end else begin
                out_st = st;
            end

            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(data, out_st, t_st),
                id: inmsg.id
            };
        end else if (input_message.body matches tagged Tag_EndToken) begin
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_message.id
            };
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
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Flatten .x) begin 
            rank <= x.rank;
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
