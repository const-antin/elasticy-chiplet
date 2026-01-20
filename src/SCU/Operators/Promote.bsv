import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PROMOTE
    `define DEBUG_PROMOTE_DISPLAY(args) $display args
`else
    `define DEBUG_PROMOTE_DISPLAY(args) if (False) $display args
`endif

typedef 4 PROMOTE_NUM_INPUTS;
typedef 4 PROMOTE_NUM_OUTPUTS;

// Promote
interface Promote_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessage) recv;
    interface SendCommit#(Maybe#(ChannelMessage)) send;
endinterface

(* synthesize *)
module mkPromote#(
    Bit#(4) stage_position
    ) (Promote_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(StopToken) rank <- mkReg(0);
        
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        let inmsg = input_message;
        if (inmsg.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            let st_out = (st >= rank) ? st + 1 : st;
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, st_out, inner_count + 1, end_token),
                id: inmsg.id
            };
        end
    endrule

    interface SendCommit send; 
        method Action ack();
            dequeued <= True;
            activityWire <= True;
        endmethod 

        method Maybe#(ChannelMessage) dataout();
            return output_message;
        endmethod 
    endinterface 

    interface RecvCommit recv;
        method Action datain(ChannelMessage msg);
            input_message <= msg;
        endmethod

        method Bool accept();
            return dequeued;
        endmethod
    endinterface 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Promote .x) begin 
            input_idx <= x.input_idx; output_idx <= x.output_idx; rank <= x.rank;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Promote PromoteState {};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        // Promote currently has no internal state to restore
        if (state matches tagged Tag_Promote .* &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        // Promote has no internal state to reset
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkPromoteSmokeTest (Empty);
    let p <- mkPromote(0);
endmodule

module mkPromoteTest (Empty); 
    let p <- mkPromote(0);

    let dummy_message = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
    };

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Maybe#(ReconfigurableMetaUnitConfig) initial_config = tagged Valid tagged Tag_Promote PromoteConfig {
        input_idx: 0,
        output_idx: 0,
        rank: 1
    };

    Maybe#(ReconfigurableMetaUnitConfig) intermediate_config = tagged Invalid;

    Reg#(Maybe#(ChannelMessage)) input_message <- mkReg(tagged Invalid);

    rule stage_output;
        output_message <= p.send.dataout();
    endrule

    rule send_input if (isValid(input_message));
        p.recv.datain(input_message.Valid);
    endrule

    rule ack_input if (p.recv.accept());
        input_message <= tagged Invalid;
    endrule

    mkAutoFSM(
        seq 
            action 
                input_message <= tagged Valid dummy_message;
            endaction  
            noAction;
            noAction;
            action 
                if (isValid(output_message)) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Output message is Valid, even through unit is not configured"));
                    $fatal(-1);
                end
            endaction 
            action 
                let x <- p.set_new_config(initial_config);
                `DEBUG_PROMOTE_DISPLAY(("Configured Promote"));
            endaction 
            action 
                let x = p.send.dataout();
                `DEBUG_PROMOTE_DISPLAY(("Output message: ", fshow(x)));
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 0) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Stop token is not 0, but it should just pass through"));
                    $fatal(-1);
                end
                p.send.ack();
            endaction 
            action 
                let cmsg_st_1 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
                };
                input_message <= tagged Valid cmsg_st_1;
            endaction 
            action 
                let x = p.send.dataout();
                `DEBUG_PROMOTE_DISPLAY(("Output message: ", fshow(x)));
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 2) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Stop token is not 2, but it should promote to 2"));
                    $fatal(-1);
                end
                p.send.ack();
            endaction
            action 
                let cmsg_st_2 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 3, 0, 1),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
                };
                input_message <= tagged Valid cmsg_st_2;
            endaction 
            action 
                let x = p.send.dataout();
                `DEBUG_PROMOTE_DISPLAY(("Output message: ", fshow(x)));
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 4) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Stop token is not 4, but it should promote to 4"));
                    $fatal(-1);
                end
                p.send.ack();
            endaction 
            action 
                if (isValid(input_message)) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Input message is Valid, but it should be invalidated"));
                    $fatal(-1);
                end
            endaction 
            action 
                `DEBUG_PROMOTE_DISPLAY(("SUCCESS: Promote unit passed all tests"));
            endaction 
        endseq 
    );
endmodule 