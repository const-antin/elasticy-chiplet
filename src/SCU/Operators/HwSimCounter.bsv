import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_HWSIMCOUNTER
    `define DEBUG_HWSIMCOUNTER_DISPLAY(args) $display args
`else
    `define DEBUG_HWSIMCOUNTER_DISPLAY(args) if (False) $display args
`endif

interface Counter_IFC; 
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();

    interface SendCommit#(Maybe#(ChannelMessage)) send;
endinterface 

(* synthesize *)
module mkCounter#(
    Bit#(4) stage_position
    ) (Counter_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;
    
    Reg#(Maybe#(UInt#(16))) cur_idx[2] <- mkCReg(2, tagged Invalid);
    Wire#(Maybe#(UInt#(16))) next_idx <- mkDWire(tagged Invalid);
    
    Reg#(Maybe#(UInt#(16))) max_idx <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& isValid(max_idx));
        // Generate counter output
        if (isValid(cur_idx[0]) &&& cur_idx[0].Valid < max_idx.Valid) begin
            StopToken st = (cur_idx[0].Valid + 1 == max_idx.Valid) ? 1 : 0;
            // Counter generates data, so we need a valid GlobalPortID - use my_id if available
            GlobalPortID gen_id = isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0};
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(cur_idx[0].Valid)), st, unpack(zeroExtend(stage_position)) + 1, truncate(pack(st))),
                id: gen_id
            };
            next_idx <= tagged Valid (cur_idx[0].Valid + 1);
            `DEBUG_HWSIMCOUNTER_DISPLAY(("Counter computed output. Cur_idx is ", fshow(cur_idx[0].Valid), " and max_idx is ", fshow(max_idx.Valid)));
        end
    endrule

    interface SendCommit send; 
        method Action ack();
            `DEBUG_HWSIMCOUNTER_DISPLAY(("Ack called. Next_idx is ", fshow(next_idx)));
            if (next_idx matches tagged Valid .v) begin
                cur_idx[1] <= next_idx;
            end
            activityWire <= True;
        endmethod 

        method Maybe#(ChannelMessage) dataout();
            return output_message;
        endmethod 
    endinterface 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Counter .x) begin 
            output_idx <= x.output_idx; max_idx <= tagged Valid x.max;
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
            my_id <= tagged Valid GlobalPortID { sid: sid, pid: x.output_idx };
        end else begin 
            max_idx <= tagged Invalid;
        end 
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED &&& isValid(cur_idx[0])) begin
            state = tagged Valid tagged Tag_Counter CounterState {cur: cur_idx[0].Valid};
        end
        cur_idx[0] <= tagged Invalid;
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Counter .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            cur_idx[0] <= tagged Valid s.cur;
            configured <= CONFIGURED;
        end 
        `DEBUG_HWSIMCOUNTER_DISPLAY(("Set state. Cur_idx is ", fshow(cur_idx[0])));
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            cur_idx[0] <= tagged Valid 0;
            configured <= CONFIGURED;
            `DEBUG_HWSIMCOUNTER_DISPLAY(("Set default config. Cur_idx is ", fshow(cur_idx[0])));
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule
