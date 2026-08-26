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

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_PARTITION 0

`define DEBUG_PARTITION_DISPLAY(args) (`DEBUG_PARTITION != 0 ? $display args : noAction)

typedef 4 PARTITION_NUM_INPUTS;
typedef 4 PARTITION_NUM_OUTPUTS;
typedef 128 PARTITION_SEL_WIDTH;

// Partition
interface Partition_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_selector;
    interface RecvCommit#(ChannelMessageBits) recv_inputs;
    interface Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessageBits))) send_outputs;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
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
    // The data and selector Ends are latched into separate registers, not two
    // slots of one Vector: a Vector write is a read-modify-write of the whole
    // register, so one shared register would make the two latch rules conflict
    // and let bsc starve one of them (see handle_*_end_token below).
    Reg#(Bool) rg_data_end_recv <- mkReg(False);
    Reg#(Bool) rg_selector_end_recv <- mkReg(False);
    // Persistent phase flags for the terminal end-token broadcast: `rg_ending`
    // stays high across every cycle needed to get the Tag_EndToken acked by
    // every active output (output_messages is a DWire and reverts to Invalid
    // each cycle unless re-driven, so a one-shot emission would silently drop
    // the token for any port that doesn't ack on the very first cycle);
    // `rg_end_done` latches once that broadcast has been fully acked, so
    // `emit_end_token_all` doesn't re-fire forever afterward.
    Reg#(Bool) rg_ending <- mkReg(False);
    Reg#(Bool) rg_end_done <- mkReg(False);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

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

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& input_message.body matches tagged Tag_Data .inner_tuple &&&
                    selector_message.body matches tagged Tag_Data .selector_tuple &&& tpl_1(selector_tuple) matches tagged Tag_Tile .selector);

        // $display("Running compute rule");

        Bit#(PARTITION_SEL_WIDTH) sel_mask = truncate(selector);             // Selector is Bit#(SELW)
        Bit#(PARTITION_NUM_OUTPUTS) local_mask = truncate(sel_mask >> min_sel_idx) & pack(active_local_outputs);
        Vector#(NUM_PORTS, Bool) token_sel_mask = unpack(local_mask);
        recipients_pending <= token_sel_mask;
        recipients_this_cycle <= token_sel_mask;
        compute_ran.send();
        `DEBUG_PARTITION_DISPLAY(("Selector bits: %0b", sel_mask));
        `DEBUG_PARTITION_DISPLAY(("local_mask   : %0b", local_mask));
        // `DEBUG_PARTITION_DISPLAY(("Enqueue input to: %s", fshow(local_mask)));

        if (tpl_2(inner_tuple) >= hold_rank_reg) begin
            at_hold_rank_boundary <= True;
        end

        // Partitioning: mask-selected get the inner message
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (local_mask[i] == 1) begin
                output_messages[i] <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tpl_1(inner_tuple), min(tpl_2(inner_tuple), hold_rank_reg), tpl_3(inner_tuple)),
                    id: input_message.id
                };
            end
        end
    endrule

    // Each End test lives in the rule predicate rather than the body. With the
    // test in the body these rules were enabled by any message on their port,
    // so they overlapped constantly and the shared latch register made them
    // conflict; the data rule won urgency and the selector rule was starved.
    // That was unrecoverable, because neither End is ever dequeued (accept_wire
    // needs compute_ran, and compute only runs on Tag_Data), so the losing
    // rule's port stayed occupied forever and begin_ending never fired.
    rule handle_data_end_token if (!reconfiguring &&& configured == CONFIGURED
                                   &&& input_message.body matches tagged Tag_EndToken);
        rg_data_end_recv <= True;
    endrule

    rule handle_selector_end_token if (!reconfiguring &&& configured == CONFIGURED
                                       &&& selector_message.body matches tagged Tag_EndToken);
        rg_selector_end_recv <= True;
    endrule

    rule begin_ending if (!reconfiguring &&& configured == CONFIGURED &&&
                         rg_data_end_recv &&& rg_selector_end_recv &&& !rg_ending);
        rg_ending <= True;
    endrule

    // Re-fires every cycle while `rg_ending` holds, re-offering the
    // Tag_EndToken only to active outputs that haven't acked it yet -- this
    // keeps the wire "powered" for slow recipients instead of dropping their
    // copy after one cycle.
    rule emit_end_token_all if (!reconfiguring &&& configured == CONFIGURED &&& rg_ending &&& !rg_end_done);
        Vector#(NUM_PORTS, Bool) recv = replicate(False);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (active_local_outputs[i] &&& !dequeued[i]) begin
                recv[i] = True;
                output_messages[i] <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: input_message.id
                };
            end
        end
        recipients_pending <= recv;
        recipients_this_cycle <= recv;
        compute_ran.send();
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

        if (rg_ending) begin
            // The end broadcast is done once every active output has ack'd
            // its copy. Latch each port's ack into `dequeued` as it arrives
            // (same as the normal-token path below) so an already-acked
            // port isn't re-offered a duplicate token on a later cycle
            // while slower ports are still catching up.
            if (all_dequeued && has_work) begin
                rg_end_done <= True;
                rg_outputs_end_token_acked[1] <= True;
                function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
                mapM_(set_false, dequeued);
            end else if (!all_dequeued) begin
                for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
                    if (who[i]) begin
                        dequeued[i] <= new_dequeued[i] || dequeued[i];
                    end
                end
            end
        end else if (all_dequeued) begin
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

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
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
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
            rg_data_end_recv <= False;
            rg_selector_end_recv <= False;
            rg_ending <= False;
            rg_end_done <= False;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            active_local_outputs <= replicate(False);
            rg_data_end_recv <= False;
            rg_selector_end_recv <= False;
            rg_ending <= False;
            rg_end_done <= False;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod


    
    
    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
