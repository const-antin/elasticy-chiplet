import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_HWSIMCOUNTER 1
`define DEBUG_HWSIMCOUNTER_DISPLAY(args) (`DEBUG_HWSIMCOUNTER != 0 ? $display args : noAction)

interface Counter_IFC; 
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);

    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface 

(* synthesize *)
module mkCounter#(
    Bit#(4) stage_position
    ) (Counter_IFC);

    Wire#(ChannelMessage) input_message <- mkWire;
    Reg#(Bool) triggered <- mkReg(False);
    Reg#(StopToken) last_st <- mkReg(0);
    Reg#(TileSt) last_t_st <- mkReg(0);
    PulseWire deq_input <- mkPulseWireOR;

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(Maybe#(UInt#(16))) cur_idx[2] <- mkCReg(2, tagged Invalid);
    Wire#(Maybe#(UInt#(16))) next_idx <- mkDWire(tagged Invalid);

    Wire#(StopToken) next_last_st <- mkDWire(0);
    Wire#(TileSt) next_last_t_st <- mkDWire(0);
    PulseWire trigger_fired <- mkPulseWire;

    // !triggered (self-driving): done once the single internal 0..max_idx-1
    // count finishes. triggered: done once the trigger stream itself sends
    // Tag_EndToken (a single count completing does NOT mean the operator is
    // done -- more trigger tiles may still be coming, mirroring the "require
    // End on every real input" rule applied elsewhere in this migration).
    Reg#(Bool) rg_count_complete <- mkReg(False);
    Wire#(Bool) next_count_complete <- mkDWire(False);
    Reg#(Bool) rg_trigger_ended <- mkReg(False);
    
    Reg#(Maybe#(UInt#(16))) max_idx <- mkReg(tagged Invalid);
    // Tag_FlatMapCounter: take the count from each trigger tile's payload
    // rather than from the config, so one operator serves ragged extents.
    Reg#(Bool) rg_dynamic_max <- mkReg(False);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);


    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    Wire#(Bool) may_dequeue_input <- mkDWire(False);

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& isValid(max_idx));
        Maybe#(UInt#(16)) cur_idx_to_use = cur_idx[0];
        StopToken st_to_use = last_st;
        TileSt t_st_to_use = last_t_st;
        // `max_idx` is a Reg, so a dynamic count learned from THIS cycle's
        // trigger would not be readable below; carry it in a local the way
        // `cur_idx_to_use` already does.
        UInt#(16) max_to_use = fromMaybe(0, max_idx);

        if (!isValid(cur_idx_to_use) &&& triggered &&& input_message.body matches tagged Tag_Data {.inner_data, .st_input, .t_st_input}) begin
            may_dequeue_input <= True;
            cur_idx_to_use = tagged Valid 0;
            // Pattern FIRST, then the Bool guard: BSV's `&&&` chain expects
            // `x matches p &&& cond`. Written the other way round
            // (`rg_dynamic_max &&& inner_data matches ...`) it compiles but the
            // decode never runs, so `max_to_use` stays 0 -- the trigger is
            // consumed (may_dequeue_input goes True) and NOTHING is emitted,
            // because the emit guard is `cur_idx < max_to_use` = `0 < 0`.
            // Standalone repro: test/SCU/Operators/FlatMapCounterTest.bsv.
            if (inner_data matches tagged Tag_Tile .n_tile &&& rg_dynamic_max) begin
                // Same tile->integer decode as Select's ctr_max
                // (`Select.bsv:408`).
                max_to_use = unpack(truncate(n_tile));
                max_idx <= tagged Valid max_to_use;
                `DEBUG_HWSIMCOUNTER_DISPLAY(("FlatMapCounter: decoded max=%0d from trigger tile", max_to_use));
            end
            st_to_use = st_input + 1;
            t_st_to_use = t_st_input;
            next_last_st <= st_to_use;
            next_last_t_st <= t_st_to_use;
            trigger_fired.send();
        end else if (!isValid(cur_idx_to_use) &&& triggered &&& input_message.body matches tagged Tag_EndToken) begin
            // No more trigger tiles will ever arrive (only reachable between
            // counts, never mid-count, mirroring dfsim's own
            // "End mid-count" debug assertion): the operator itself is done.
            may_dequeue_input <= True;
            rg_trigger_ended <= True;
        end

        if (isValid(cur_idx_to_use) &&& cur_idx_to_use.Valid < max_to_use) begin
            Bool is_last = (cur_idx_to_use.Valid + 1 == max_to_use);

            if (is_last) begin
                next_idx <= tagged Invalid;
                next_count_complete <= True;
            end else begin
                next_idx <= tagged Valid (cur_idx_to_use.Valid + 1);
            end

            StopToken out_st = is_last ? st_to_use : 0;

            GlobalPortID gen_id = isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0};
            // dfsim hw_sim_counter.rs mutates the trigger tile in place, so
            // the trigger's t_st rides on every emitted index.
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(cur_idx_to_use.Valid)), out_st, t_st_to_use),
                id: gen_id
            };

            `DEBUG_HWSIMCOUNTER_DISPLAY(("Counter computed output. Cur_idx is ", fshow(cur_idx_to_use.Valid), " and max is ", fshow(max_to_use)));
        end
    endrule

    rule emit_end_token if (!reconfiguring &&& configured == CONFIGURED &&& isValid(max_idx)
                            &&& ((triggered && rg_trigger_ended) || (!triggered && rg_count_complete))
                            &&& rg_outputs_end_token_acked[0] == False);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: (isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0})
        };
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
                last_t_st <= next_last_t_st;
            end
            // Only commit "count complete" once the final index tile this
            // cycle's output actually carried has genuinely been consumed
            // (ack() firing) -- otherwise, under backpressure, `compute`
            // simply keeps re-presenting the same final tile next cycle.
            if (next_count_complete) begin
                rg_count_complete <= True;
            end
            if (may_dequeue_input) begin
                deq_input.send();
            end
            if (output_message matches tagged Valid .m &&& m.body matches tagged Tag_EndToken) begin
                rg_outputs_end_token_acked[1] <= True;
            end
        endmethod 

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod 
    endinterface 

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Counter .x) begin 
            output_idx <= x.output_idx; max_idx <= tagged Valid x.max;
            rg_dynamic_max <= False;
            my_id <= tagged Valid GlobalPortID { sid: sid, pid: zeroExtend(x.output_idx) };
            if (x.input_idx matches tagged Valid .input_idx) begin
                triggered <= True;
                cur_idx[0] <= tagged Invalid;
            end else begin
                triggered <= False;
                cur_idx[0] <= tagged Valid 0;
                last_st <= 1;
            end
            rg_count_complete <= False;
            rg_trigger_ended <= False;
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else if (new_config matches tagged Valid .v &&& v matches tagged Tag_FlatMapCounter .x) begin
            // Always triggered, and the count arrives with each trigger tile.
            // `max_idx` starts Valid 0 so `compute`'s `isValid(max_idx)` guard
            // admits the rule; the real count is learned on the trigger and
            // used via `max_to_use` in the same cycle.
            output_idx <= x.output_idx;
            max_idx <= tagged Valid 0;
            rg_dynamic_max <= True;
            my_id <= tagged Valid GlobalPortID { sid: sid, pid: zeroExtend(x.output_idx) };
            triggered <= True;
            cur_idx[0] <= tagged Invalid;
            rg_count_complete <= False;
            rg_trigger_ended <= False;
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            max_idx <= tagged Invalid;
            rg_dynamic_max <= False;
            rg_count_complete <= False;
            rg_trigger_ended <= False;
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod
    

    
    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
