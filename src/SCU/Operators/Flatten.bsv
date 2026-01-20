import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import DebugFlags::*;

`ifdef DEBUG_FLATTEN `define DEBUG_FLATTEN_DISPLAY(args) $display args `else `define DEBUG_FLATTEN_DISPLAY(args) if (False) $display args `endif

typedef 4 FLATTEN_NUM_INPUTS;
typedef 4 FLATTEN_NUM_OUTPUTS;

// Flatten
interface Flatten_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface RecvCommit#(ChannelMessage) recv;
    interface SendCommit#(Maybe#(ChannelMessage)) send;
endinterface

(* synthesize *)
module mkFlatten#(
    Bit#(4) stage_position
    ) (Flatten_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(StopToken) rank <- mkReg(0);
        
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Wire#(Bool) dequeued <- mkDWire(False);
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        // Handle input for selected slot
        let inmsg = input_message;
        if (inmsg.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            
            StopToken out_st;
            if (st == rank) begin
                out_st = st - 1;
            end else if (st > rank) begin
                out_st = st - 1;
            end else begin
                out_st = st;
            end

            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(inner_data, out_st, inner_count + 1, end_token),
                id: inmsg.id
            };
            activityWire <= True;
        end
    endrule

    interface SendCommit send; 
        method Action ack();
            dequeued <= True;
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
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Flatten .x) begin 
            rank <= x.rank;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Flatten FlattenState{};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Flatten .* &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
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

module mkFlattenSmokeTest (Empty);
    let f <- mkFlatten(0);
endmodule

module mkFlattenTest (Empty); 
    let f <- mkFlatten(0);

    let dummy_message = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
    };

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Maybe#(ReconfigurableMetaUnitConfig) initial_config = tagged Valid tagged Tag_Flatten FlattenConfig {
        input_idx: 0,
        output_idx: 0,
        rank: 1
    };

    Maybe#(ReconfigurableMetaUnitConfig) intermediate_config = tagged Invalid;

    Reg#(Maybe#(ChannelMessage)) input_message <- mkReg(tagged Invalid);

    rule stage_output;
        output_message <= f.send.dataout();
    endrule

    rule send_input if (isValid(input_message));
        f.recv.datain(input_message.Valid);
    endrule

    rule ack_input if (f.recv.accept());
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
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Output message is Valid, even through unit is not configured"));
                    $fatal(-1);
                end
            endaction 
            action 
                let x <- f.set_new_config(initial_config);
                `DEBUG_FLATTEN_DISPLAY(("Configured Flatten"));
            endaction 
            action 
                let x = f.send.dataout();
                `DEBUG_FLATTEN_DISPLAY(("Output message: ", fshow(x)));
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 0) begin
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Stop token is not 0, but it should just pass through (st < rank)"));
                    $fatal(-1);
                end
                f.send.ack();
            endaction 
            action 
                let cmsg_st_1 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
                };
                input_message <= tagged Valid cmsg_st_1;
            endaction 
            action 
                let x = f.send.dataout();
                `DEBUG_FLATTEN_DISPLAY(("Output message: ", fshow(x)));
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 0) begin
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Stop token is not 0, but it should flatten to 0 (st == rank)"));
                    $fatal(-1);
                end
                f.send.ack();
            endaction
            action 
                let cmsg_st_2 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 3, 0, 1),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
                };
                input_message <= tagged Valid cmsg_st_2;
            endaction 
            action 
                let x = f.send.dataout();
                `DEBUG_FLATTEN_DISPLAY(("Output message: ", fshow(x)));
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 2) begin
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Stop token is not 2, but it should flatten to 2 (st > rank)"));
                    $fatal(-1);
                end
                f.send.ack();
            endaction 
            action 
                if (isValid(input_message)) begin
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Input message is Valid, but it should be invalidated"));
                    $fatal(-1);
                end
            endaction 
            action 
                `DEBUG_FLATTEN_DISPLAY(("SUCCESS: Flatten unit passed all tests"));
            endaction 
        endseq 
    );
endmodule

