import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import ConfigReg::*;
import StmtFSM::*;
import Connectable::*;

`ifdef DEBUG_PARTITION `define DEBUG_PARTITION_DISPLAY(args) $display args `else `define DEBUG_PARTITION_DISPLAY(args) if (False) $display args `endif

typedef 4 PARTITION_NUM_INPUTS;
typedef 4 PARTITION_NUM_OUTPUTS;
typedef 128 PARTITION_SEL_WIDTH;

// Partition
interface Partition_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_selector;
    interface RecvCommit#(ChannelMessageBits) recv_inputs;
    interface Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessageBits))) send_outputs;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

// TODO: Subtract the stop token of the select stream from the partition stream. 
(* synthesize *)
module mkPartition#(
    Bit#(4) stage_position
    ) (Partition_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    // Constant after reconfig: which outputs belong to this partition
    Reg#(Vector#(NUM_PORTS, Bool)) active_local_outputs <- mkConfigReg(replicate(False));
    // Who we sent to for the current pending token: mask, or all active on end token (cleared when all acked)
    Reg#(Vector#(NUM_PORTS, Bool)) recipients_pending <- mkConfigReg(replicate(False));
    // Same-cycle: who we sent to this token (for II=1 when all accept this cycle)
    Wire#(Vector#(NUM_PORTS, Bool)) recipients_this_cycle <- mkDWire(replicate(False));
    PulseWire compute_ran <- mkPulseWire;

    Wire#(Bool) is_end <- mkDWire(False);
    
    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(ChannelMessage) selector_message <- mkWire;

    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    Vector#(NUM_PORTS, Reg#(Bool)) dequeued <- replicateM(mkConfigReg(False));
    Wire#(Bool) accept_wire <- mkDWire(False);
    Wire#(Bool) sel_accept_wire <- mkDWire(False);
    Wire#(Bool) at_hold_rank_boundary <- mkDWire(False);
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(UInt#(TLog#(MAX_PARTITION))) min_sel_idx <- mkReg(0);
    Reg#(StopToken) hold_rank_reg <- mkReg(0);

    Wire#(Bool) activityWire <- mkDWire(False);
    
    rule display_compute_condition;
    // $display("compute rule conditions: %s", 
    //     // fshow(tuple4(
    //     //     !reconfiguring,
    //     //     (configured == CONFIGURED),
    //     //     input_message.body, 
    //     //     selector_message.body
    //     // ))
    // );
    endrule 

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& input_message.body matches tagged Tag_Inner .inner_tuple &&& 
                    selector_message.body matches tagged Tag_Inner .selector_tuple &&& tpl_1(selector_tuple) matches tagged Tag_Tile .selector); 

        $display("Running compute rule");

        Bit#(PARTITION_SEL_WIDTH) sel_mask = truncate(selector);             // Selector is Bit#(SELW)
        Bit#(PARTITION_NUM_OUTPUTS) local_mask = truncate(sel_mask >> min_sel_idx);
        Vector#(NUM_PORTS, Bool) token_sel_mask = unpack(local_mask);
        // On end token we send to all active (mask gets inner, active\mask get Tag_End); else just mask
        Vector#(NUM_PORTS, Bool) recv = (tpl_4(inner_tuple) == 1) ? active_local_outputs : token_sel_mask;
        recipients_pending <= recv;
        recipients_this_cycle <= recv;
        compute_ran.send();
        `DEBUG_PARTITION_DISPLAY(("Selector bits: %0b", sel_mask));
        `DEBUG_PARTITION_DISPLAY(("local_mask   : %0b", local_mask));
        // `DEBUG_PARTITION_DISPLAY(("Enqueue input to: %s", fshow(local_mask)));

        if (tpl_4(inner_tuple) == 1) begin
            is_end <= True;
        end
        if (tpl_2(inner_tuple) >= hold_rank_reg) begin
            at_hold_rank_boundary <= True;
        end

        // Partitioning: mask-selected get the inner message; on end token, active\mask get a bare end signal
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (local_mask[i] == 1) begin 
                output_messages[i] <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1, tpl_4(inner_tuple)), 
                    id: input_message.id
                };
            end else if (tpl_4(inner_tuple) == 1 && active_local_outputs[i]) begin
                output_messages[i] <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_EndToken, 0, tpl_3(inner_tuple) + 1, 1),
                    id: input_message.id
                };
            end
        end
    endrule 

    rule accept if (!reconfiguring &&& configured == CONFIGURED);
        // Use same-cycle recipients when compute ran (for II=1); else pending from previous token
        Vector#(NUM_PORTS, Bool) who = compute_ran ? recipients_this_cycle : recipients_pending;
        Bool all_dequeued = True;
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (who[i]) begin
                all_dequeued = all_dequeued && (new_dequeued[i] || dequeued[i]);
            end
        end
        // $display("Setting accept_wire to %d", all_dequeued);
        Bool has_work = compute_ran || (pack(who) != 0);
        accept_wire <= all_dequeued && has_work;
        if (hold_rank_reg == 0) begin
            sel_accept_wire <= all_dequeued && has_work;
        end else begin
            sel_accept_wire <= all_dequeued && has_work && at_hold_rank_boundary;
        end

        if (all_dequeued) begin
            `DEBUG_PARTITION_DISPLAY(("All dequeued"));
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
            if (!compute_ran) recipients_pending <= replicate(False);
        end else begin 
            for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
                if (who[i]) begin
                    dequeued[i] <= new_dequeued[i] || dequeued[i];
                end
            end
        end 
        activityWire <= pack(readVReg(new_dequeued)) != 0;
    endrule

    interface RecvCommit recv_selector;
        method Action datain(ChannelMessageBits msg_bits);
            selector_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return sel_accept_wire;
        endmethod
    endinterface 

    interface RecvCommit recv_inputs;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    method Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessageBits))) send_outputs();
        function SendCommit#(Maybe#(ChannelMessageBits)) mkSendInterface(Integer i);
            return (interface SendCommit;
                method Action ack();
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

        Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessageBits))) send_vec = genWith(mkSendInterface);
        return send_vec;
    endmethod

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Partition .x) begin 
            min_sel_idx <= x.min_sel_idx;
            hold_rank_reg <= x.hold_rank;
            Vector#(NUM_PORTS, Bool) local_active = replicate(False);
            UInt#(TAdd#(1, TLog#(NUM_PORTS))) count = 0;
            for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                if (x.output_idx[i] matches tagged Valid .v &&& count < fromInteger(valueOf(NUM_PORTS))) begin
                    local_active[count] = True;
                    count = count + 1;
                end
            end
            active_local_outputs <= local_active;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
            active_local_outputs <= replicate(False);
        end 
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Partition PartitionState { dequeued: readVReg(dequeued)};
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Partition .x &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            function Action set_reg(Tuple2#(Reg#(Bool), Bool) x) = action x.fst <= x.snd; endaction;
            mapM_(set_reg, zip(dequeued, x.dequeued));
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
            configured <= CONFIGURED;
        end
    endmethod
    
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

