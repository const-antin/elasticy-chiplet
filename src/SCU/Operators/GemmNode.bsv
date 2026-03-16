
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"

`define DEBUG_GEMMNODE 1
`ifdef DEBUG_GEMMNODE
`define DEBUG_GEMMNODE_DISPLAY(args) $display args
`else
`define DEBUG_GEMMNODE_DISPLAY(args) if (False) $display args
`endif

interface GemmNode_IFC;
    interface RecvCommit#(ChannelMessageBits) recv_a;
    interface RecvCommit#(ChannelMessageBits) recv_b;
    interface RecvCommit#(ChannelMessageBits) recv_c;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_a;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_b;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_c;

    method ActionValue#(Maybe#(GemmNodeState)) set_new_config_raw(Maybe#(GemmNodeConfig) cfg);
    method Action set_state_raw(Maybe#(GemmNodeState) st);
    method Action set_default_config();
    method Bool active();
endinterface

module mkGemmNode#(
    function Tile compute_product(Tile a, Tile b),
    function Tile accumulate(Tile partial, Tile incoming),
    Bit#(4) stage_position
    ) (GemmNode_IFC);

    // Configurable parameters
    Reg#(UInt#(8)) num_weight_loads_reg <- mkReg(0);
    Reg#(UInt#(8)) size_reg <- mkReg(0);
    Reg#(Bool) is_left_reg <- mkReg(False);
    Reg#(Bool) is_top_reg <- mkReg(False);

    // ConfigReg for state shared between produce rules (read) and accept rule (write).
    // ConfigReg allows concurrent read+write: read returns beginning-of-cycle value,
    // write takes effect next cycle. No CReg port conflicts.

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(GemmNodePhase) phase <- mkConfigReg(tagged GemmPhase_LoadingWeights 0);
    Reg#(Tile) stored_weight <- mkConfigRegU;
    Reg#(UInt#(8)) prefetch_count <- mkConfigReg(0);
    Reg#(Bool) prefetch_done <- mkConfigReg(False);

    // Input wires
    Wire#(ChannelMessage) input_a <- mkWire;
    Wire#(Maybe#(ChannelMessage)) input_b <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) input_c <- mkDWire(tagged Invalid);

    // Combinational outputs (Partition-style DWires)
    Wire#(Maybe#(ChannelMessage)) output_a <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_b <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_c <- mkDWire(tagged Invalid);

    // Ack signals from downstream
    Wire#(Bool) new_a_acked <- mkDWire(False);
    Wire#(Bool) new_b_acked <- mkDWire(False);
    Wire#(Bool) new_c_acked <- mkDWire(False);

    // Persisted partial-ack state for multi-cycle backpressure
    Reg#(Bool) a_dequeued <- mkConfigReg(False);
    Reg#(Bool) b_dequeued <- mkConfigReg(False);
    Reg#(Bool) c_dequeued <- mkConfigReg(False);

    // Input acceptance signals
    Wire#(Bool) accept_a_wire <- mkDWire(False);
    Wire#(Bool) accept_b_wire <- mkDWire(False);
    Wire#(Bool) accept_c_wire <- mkDWire(False);

    // Signals from produce rules to accept rule (DWires + PulseWires only)
    PulseWire compute_ran <- mkPulseWire;
    Wire#(Bool) drain_wire <- mkDWire(False);
    Wire#(UInt#(8)) compute_count_wire <- mkDWire(0);

    PulseWire loading_passthrough_ran <- mkPulseWire;
    Wire#(UInt#(8)) loading_cur_wire <- mkDWire(0);
    PulseWire loading_store_ran <- mkPulseWire;
    Wire#(Tile) store_tile_wire <- mkDWire(?);

    PulseWire prefetch_passthrough_ran <- mkPulseWire;
    PulseWire prefetch_store_ran <- mkPulseWire;

    Wire#(Bool) activityWire <- mkDWire(False);

    // ======== PRODUCE RULES: write DWires only, no register updates ========

    rule loading_weights if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        phase matches tagged GemmPhase_LoadingWeights .cur &&&
        cur < num_weight_loads_reg
    );
        if (input_b matches tagged Valid .b_msg &&&
            b_msg.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Tile .b_tile) begin
                if (cur + 1 < num_weight_loads_reg) begin
                    output_b <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                        id: b_msg.id,
                        ctr: 0
                    };
                    loading_passthrough_ran.send();
                    loading_cur_wire <= cur;
                    // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: loading passthrough, cur=%0d", cur));
                end else begin
                    loading_store_ran.send();
                    store_tile_wire <= b_tile;
                    // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: loading store (last weight)"));
                end
            end
        end
    endrule

    rule compute_left if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        is_left_reg &&&
        phase matches tagged GemmPhase_Computing .compute_count
    );
        if (input_a.body matches tagged Tag_Inner .inner_tuple_a) begin
            let {a_data, a_st, a_inner_count, a_end_token} = inner_tuple_a;
            if (a_data matches tagged Tag_Tile .a_tile) begin
                let pres = compute_product(a_tile, stored_weight);

                output_c <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile pres, a_st, a_inner_count + 1, a_end_token),
                    id: input_a.id,
                    ctr: 0
                };

                if (!is_top_reg)
                    output_a <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(a_data, a_st, a_inner_count + 1, a_end_token),
                        id: input_a.id,
                        ctr: input_a.ctr
                    };

                compute_ran.send();
                drain_wire <= (compute_count + 1 >= size_reg);
                compute_count_wire <= compute_count;

                // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: compute_left, count=%0d", compute_count));
            end
        end
    endrule

    rule compute_right if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        !is_left_reg &&&
        phase matches tagged GemmPhase_Computing .compute_count &&&
        input_c matches tagged Valid .c_msg
    );
        if (input_a.body matches tagged Tag_Inner .inner_tuple_a &&&
            c_msg.body matches tagged Tag_Inner .inner_tuple_c) begin
            let {a_data, a_st, a_inner_count, a_end_token} = inner_tuple_a;
            let {c_data, c_st, c_inner_count, c_end_token} = inner_tuple_c;
            if (a_data matches tagged Tag_Tile .a_tile &&& c_data matches tagged Tag_Tile .c_tile) begin
                let pres = compute_product(a_tile, stored_weight);
                let out_tile = accumulate(pres, c_tile);

                output_c <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile out_tile, c_st, c_inner_count + 1, c_end_token),
                    id: c_msg.id,
                    ctr: 0
                };

                if (!is_top_reg)
                    output_a <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(a_data, a_st, a_inner_count + 1, a_end_token),
                        id: input_a.id,
                        ctr: input_a.ctr
                    };

                compute_ran.send();
                drain_wire <= (compute_count + 1 >= size_reg);
                compute_count_wire <= compute_count;

                // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: compute_right, count=%0d", compute_count));
            end
        end
    endrule

    rule prefetch_weight if (
        !reconfiguring &&&
        configured == CONFIGURED &&&
        phase matches tagged GemmPhase_Computing .* &&&
        !prefetch_done
    );
        if (input_b matches tagged Valid .b_msg &&&
            b_msg.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Tile .b_tile) begin
                if (prefetch_count + 1 < num_weight_loads_reg) begin
                    output_b <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                        id: b_msg.id,
                        ctr: 0
                    };
                    prefetch_passthrough_ran.send();
                    // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: prefetch passthrough, count=%0d", prefetch_count));
                end else begin
                    prefetch_store_ran.send();
                    // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: prefetch store (last weight seen)"));
                end
            end
        end
    endrule

    // ======== ACCEPT RULE: all state updates + input consumption ========
    // Scheduling: produce → downstream consumer → accept (all in one cycle)

    rule accept if (!reconfiguring &&& configured == CONFIGURED);
        GemmNodePhase np = phase;
        Tile nsw = stored_weight;
        UInt#(8) npc = prefetch_count;
        Bool npd = prefetch_done;
        Bool nad = a_dequeued;
        Bool nbd = b_dequeued;
        Bool ncd = c_dequeued;
        Bool a_accept = False;
        Bool b_accept = False;
        Bool c_accept = False;

        if (loading_store_ran) begin
            nsw = store_tile_wire;
            np = tagged GemmPhase_Computing 0;
            npc = 0;
            npd = False;
            b_accept = True;
            // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: accept loading store -> COMPUTING"));

        end else if (loading_passthrough_ran || b_dequeued) begin
            if (new_b_acked || b_dequeued) begin
                np = tagged GemmPhase_LoadingWeights (loading_cur_wire + 1);
                nbd = False;
                b_accept = True;
                // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: accept loading passthrough"));
            end

        end else begin
            // ---- COMPUTING phase ----

            // Prefetch B channel: mark done when last weight is seen but leave
            // the weight at the upstream FIFO (don't accept B yet).
            if (prefetch_store_ran) begin
                npc = prefetch_count + 1;
                npd = True;
                // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: accept prefetch done (weight held at FIFO)"));
            end else if (prefetch_passthrough_ran) begin
                if (new_b_acked || b_dequeued) begin
                    npc = prefetch_count + 1;
                    nbd = False;
                    b_accept = True;
                    // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: accept prefetch passthrough"));
                end
            end

            if (compute_ran || a_dequeued || c_dequeued) begin
                let a_done = is_top_reg || new_a_acked || a_dequeued;
                let c_done = new_c_acked || c_dequeued;
                if (compute_ran && a_done && c_done) begin
                    a_accept = True;
                    if (!is_left_reg) c_accept = True;
                    nad = False;
                    ncd = False;

                    if (drain_wire) begin
                        // Consume the prefetched weight directly from the FIFO input
                        if (prefetch_done &&&
                            input_b matches tagged Valid .b_msg &&&
                            b_msg.body matches tagged Tag_Inner .bt) begin
                            let {bd, bs, bc, be} = bt;
                            if (bd matches tagged Tag_Tile .tile) begin
                                nsw = tile;
                                b_accept = True;
                            end
                            np = tagged GemmPhase_Computing 0;
                            npc = 0;
                            npd = False;
                            // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: accept swap -> COMPUTING 0"));
                        end else begin
                            np = tagged GemmPhase_LoadingWeights 0;
                            // `DEBUG_GEMMNODE_DISPLAY(("GemmNode: accept drain -> LOADING_WEIGHTS"));
                        end
                    end else begin
                        np = tagged GemmPhase_Computing (compute_count_wire + 1);
                    end
                end else begin
                    if (new_a_acked) nad = True;
                    if (new_c_acked) ncd = True;
                end
            end
        end

        phase <= np;
        stored_weight <= nsw;
        prefetch_count <= npc;
        prefetch_done <= npd;
        a_dequeued <= nad;
        b_dequeued <= nbd;
        c_dequeued <= ncd;
        accept_a_wire <= a_accept;
        accept_b_wire <= b_accept;
        accept_c_wire <= c_accept;
        activityWire <= new_a_acked || new_b_acked || new_c_acked;
    endrule

    // ---- Configuration methods ----
    method ActionValue#(Maybe#(GemmNodeState)) set_new_config_raw(Maybe#(GemmNodeConfig) cfg);
        reconfiguring.send();
        let prev_configured = configured;

        if (cfg matches tagged Valid .x) begin
            num_weight_loads_reg <= x.num_weight_loads;
            size_reg <= x.size;
            is_left_reg <= x.is_left;
            is_top_reg <= x.is_top;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin
            configured <= NOT_SELECTED;
        end

        Maybe#(GemmNodeState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid GemmNodeState {
                phase: phase,
                stored_weight: tagged Valid stored_weight,
                prefetch_count: prefetch_count,
                prefetch_done: prefetch_done
            };
        end
        return state;
    endmethod

    method Action set_state_raw(Maybe#(GemmNodeState) st);
        reconfiguring.send();
        if (st matches tagged Valid .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            phase <= s.phase;
            if (s.stored_weight matches tagged Valid .w)
                stored_weight <= w;
            prefetch_count <= s.prefetch_count;
            prefetch_done <= s.prefetch_done;
            a_dequeued <= False;
            b_dequeued <= False;
            c_dequeued <= False;
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            phase <= tagged GemmPhase_LoadingWeights 0;
            prefetch_count <= 0;
            prefetch_done <= False;
            a_dequeued <= False;
            b_dequeued <= False;
            c_dequeued <= False;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod

    // ---- CommitIfc interfaces ----
    interface RecvCommit recv_a;
        method Action datain(ChannelMessageBits msg_bits);
            input_a <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_a_wire;
        endmethod
    endinterface

    interface RecvCommit recv_b;
        method Action datain(ChannelMessageBits msg_bits);
            input_b <= tagged Valid unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_b_wire;
        endmethod
    endinterface

    interface RecvCommit recv_c;
        method Action datain(ChannelMessageBits msg_bits);
            input_c <= tagged Valid unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_c_wire;
        endmethod
    endinterface

    interface SendCommit send_a;
        method Action ack();
            new_a_acked <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            if (!a_dequeued) return fmap(pack, output_a);
            else return tagged Invalid;
        endmethod
    endinterface

    interface SendCommit send_b;
        method Action ack();
            new_b_acked <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            if (!b_dequeued) return fmap(pack, output_b);
            else return tagged Invalid;
        endmethod
    endinterface

    interface SendCommit send_c;
        method Action ack();
            new_c_acked <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            if (!c_dequeued) return fmap(pack, output_c);
            else return tagged Invalid;
        endmethod
    endinterface

endmodule
