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

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
endinterface 

(* synthesize *)
module mkCounter#(
    Bit#(4) stage_position
    ) (Counter_IFC);

    Wire#(ChannelMessage) input_message <- mkWire;
    Reg#(Bool) triggered <- mkReg(False);
    Reg#(StopToken) last_st <- mkReg(0);
    Reg#(EndToken) last_end <- mkReg(0);
    PulseWire deq_input <- mkPulseWireOR;

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    
    Reg#(Maybe#(UInt#(16))) cur_idx[2] <- mkCReg(2, tagged Invalid);
    Wire#(Maybe#(UInt#(16))) next_idx <- mkDWire(tagged Invalid);

    Wire#(StopToken) next_last_st <- mkDWire(0);
    Wire#(EndToken) next_last_end <- mkDWire(0);
    PulseWire trigger_fired <- mkPulseWire;
    
    Reg#(Maybe#(UInt#(16))) max_idx <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);

    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Wire#(Bool) may_dequeue_input <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& isValid(max_idx));
        Maybe#(UInt#(16)) cur_idx_to_use = cur_idx[0];
        StopToken st_to_use = last_st;
        EndToken end_to_use = last_end;

        if (!isValid(cur_idx_to_use) &&& triggered &&& input_message.body matches tagged Tag_Inner {.inner_data, .st_input, .inner_count, .end_token}) begin 
            may_dequeue_input <= True;
            cur_idx_to_use = tagged Valid 0;
            st_to_use = st_input + 1;
            end_to_use = end_token;
            next_last_st <= st_to_use;
            next_last_end <= end_to_use;
            trigger_fired.send();
        end 

        if (isValid(cur_idx_to_use) &&& cur_idx_to_use.Valid < max_idx.Valid) begin
            Bool is_last = (cur_idx_to_use.Valid + 1 == max_idx.Valid);

            if (is_last) begin
                next_idx <= tagged Invalid;
            end else begin 
                next_idx <= tagged Valid (cur_idx_to_use.Valid + 1);
            end

            StopToken out_st = is_last ? st_to_use : 0;
            EndToken out_end = is_last ? end_to_use : 0;

            GlobalPortID gen_id = isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0};
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile extend(pack(cur_idx_to_use.Valid)), out_st, unpack(zeroExtend(stage_position)) + 1, out_end),
                id: gen_id,
                ctr: 0
            };
            
            `DEBUG_HWSIMCOUNTER_DISPLAY(("Counter computed output. Cur_idx is ", fshow(cur_idx_to_use.Valid), " and max_idx is ", fshow(max_idx.Valid)));
        end
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return may_dequeue_input;
        endmethod
    endinterface 

    interface SendCommit send; 
        method Action ack();
            `DEBUG_HWSIMCOUNTER_DISPLAY(("Ack called. Next_idx is ", fshow(next_idx)));
            if (next_idx matches tagged Valid .v) begin
                cur_idx[1] <= next_idx;
            end else begin
                cur_idx[1] <= tagged Invalid;
            end
            if (trigger_fired) begin
                last_st <= next_last_st;
                last_end <= next_last_end;
            end
            if (may_dequeue_input) begin 
                deq_input.send();
            end
            activityWire <= True;
        endmethod 

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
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
            if (x.input_idx matches tagged Valid .input_idx) begin
                triggered <= True;
            end else begin 
                triggered <= False;
            end
        end else begin 
            max_idx <= tagged Invalid;
        end 
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED &&& isValid(cur_idx[0])) begin
            state = tagged Valid tagged Tag_Counter CounterState {cur: cur_idx[0].Valid, st: last_st};
        end
        cur_idx[0] <= tagged Invalid;
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Counter .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            cur_idx[0] <= tagged Valid s.cur;
            configured <= CONFIGURED;
            last_st <= s.st;
        end 
        `DEBUG_HWSIMCOUNTER_DISPLAY(("Set state. Cur_idx is ", fshow(cur_idx[0])));
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            if (triggered) begin 
                cur_idx[0] <= tagged Invalid;
            end else begin 
                cur_idx[0] <= tagged Valid 0;
                last_st <= 1;
                last_end <= 1;
            end 
            configured <= CONFIGURED;
            `DEBUG_HWSIMCOUNTER_DISPLAY(("Set default config. Cur_idx is ", fshow(cur_idx[0])));
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule
